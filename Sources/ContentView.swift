import ZIPFoundation
import SwiftUI
import WebKit
import Combine
import UIKit
import AVKit
import AVFoundation
import Network
import UniformTypeIdentifiers
import Photos
import QuickLook
#if canImport(VLCKit)
import VLCKit
#endif


// MARK: - Models

enum AvCategory: String, Codable, CaseIterable, Identifiable {
    case all = "All"
    case video = "Videos"
    case image = "Images"
    case document = "Docs"
    case software = "Apps & ZIP"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .all: return "tray.full.fill"
        case .video: return "film.fill"
        case .image: return "photo.fill"
        case .document: return "doc.text.fill"
        case .software: return "archivebox.fill"
        }
    }
}

enum AvEngine: String, Codable { case video, background, wkDownload, localBlob }
enum AvDLStatus: String, Codable { case queued, downloading, paused, waitingForNetwork, merging, converting, completed, failed, cancelled }

struct AvFavorite: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var colorHex: String
}

struct AvHistoryEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var date: Date
}

struct AvReadingItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String
    var addedDate: Date
}

struct AvExportURL: Identifiable {
    let id = UUID()
    let url: URL
}

struct AvDetectedVideo: Identifiable, Hashable {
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
    var isOriginal: Bool = false
    var isActiveMatch: Bool = false
    var targetCompressHeight: Int? = nil
    var sourceGroup: String = ""
    var detectedAt: Date = Date()
}

struct AvDownloadItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var qualityLabel: String
    var sourceURL: String
    var refererURL: String
    var format: String
    var localFileName: String
    var category: AvCategory
    var engine: AvEngine
    var status: AvDLStatus
    var progress: Double
    var downloadedBytes: Int64
    var totalBytes: Int64
    var speedBytesPerSec: Double
    var statusNote: String?
    var detectedType: String? = nil
    var replacing: UUID? = nil
    var replaceName: String? = nil
    var wifiRequired: Bool? = nil
    var exportAfter: Bool? = nil
    var folderBookmark: Data? = nil
    var extractWhenDone: Bool? = nil
    var errorMessage: String?
    var targetCompressHeight: Int?
    var createdAt = Date()
}

extension AvDownloadItem {
    var managed: Bool { engine == .background || engine == .video }
    var eta: String {
        guard speedBytesPerSec >= 1, totalBytes > downloadedBytes else { return "" }
        let seconds = min(31536000, Double(totalBytes - downloadedBytes) / speedBytesPerSec)
        return " · " + avFmtDur(max(1, seconds)) + " left"
    }
}

struct AvPendingDownload: Identifiable {
    let id = UUID()
    let url: URL
    let referer: String
    let filename: String
    let mimeType: String?
    let expectedBytes: Int64
    let category: AvCategory
    let store: WKWebsiteDataStore
    var answer: AvDestinationAnswer? = nil
    var photos = false
}

struct AvScreenshotResult: Identifiable {
    let id = UUID()
    let image: UIImage
    let fileURL: URL
    let pageTitle: String
    var savedToPhotos: Bool
    var statusText: String
    var temporary = false
}

enum AvStartSection: Int, CaseIterable {
    case favorites = 0, bookmarks, readingList, history, downloads
    var label: String { ["Favorites", "Bookmarks", "Reading List", "History", "Downloads"][rawValue] }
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

// MARK: - File, Photo & Formatting Helpers

private enum AvFile {
    static let dlExts: Set<String> = ["zip","rar","7z","tar","gz","bz2","xz","exe","msi","dmg","pkg","apk","ipa","deb","iso","doc","docx","xls","xlsx","ppt","pptx","csv","txt","rtf","epub","json","xml","mp3","m4a","wav","flac","ogg","aac","pdf","mkv","avi","flv","wmv"]
    static let imgExts: Set<String> = ["jpg","jpeg","png","webp","heic","heif","gif","bmp","svg","tiff","ico"]
    static let docExts: Set<String> = ["pdf","doc","docx","xls","xlsx","ppt","pptx","csv","txt","rtf","epub","md","pages","numbers","key","json","xml"]
    static let vidExts: Set<String> = ["mp4","m4v","mov","webm","mkv","ts","m3u8","avi","flv","wmv","divx","mpg","mpeg","3gp","ogv","vob"]
    static let vlcExts: Set<String> = ["mkv","avi","flv","wmv","webm","divx","mpg","mpeg","3gp","ogv","vob"]

    static func needsVLC(_ u: URL) -> Bool { vlcExts.contains(u.pathExtension.lowercased()) }
    static func isDownloadableURL(_ u: URL) -> Bool { dlExts.contains(u.pathExtension.lowercased()) }
    static func isPDF(response: URLResponse?, url: URL?) -> Bool {
        (response?.mimeType ?? "").lowercased().contains("application/pdf") || url?.pathExtension.lowercased() == "pdf"
    }
    static func category(filename: String, mime: String?) -> AvCategory {
        let ext = (filename as NSString).pathExtension.lowercased()
        let m = (mime ?? "").lowercased()
        if vidExts.contains(ext) || m.hasPrefix("video/") || m.contains("mpegurl") || m.contains("matroska") { return .video }

        if imgExts.contains(ext) || m.hasPrefix("image/") { return .image }
        if docExts.contains(ext) || m.contains("pdf") || m.contains("word") || m.contains("excel") || m.contains("spreadsheet") || m.contains("presentation") || m.hasPrefix("text/") { return .document }
        return .software
    }
    static func mimeExt(_ mime: String?) -> String? {
        guard let m = mime?.lowercased().split(separator: ";").first.map({ $0.trimmingCharacters(in: .whitespaces) }) else { return nil }
        let map: [String: String] = [
            "image/jpeg":"jpg","image/png":"png","image/webp":"webp","image/gif":"gif","image/heic":"heic","image/svg+xml":"svg",
            "application/pdf":"pdf","application/zip":"zip","application/x-rar-compressed":"rar","application/vnd.rar":"rar",
            "application/x-7z-compressed":"7z","application/gzip":"gz","application/vnd.android.package-archive":"apk",
            "application/msword":"doc","application/vnd.openxmlformats-officedocument.wordprocessingml.document":"docx",
            "application/vnd.ms-excel":"xls","application/vnd.openxmlformats-officedocument.spreadsheetml.sheet":"xlsx",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation":"pptx","text/csv":"csv",
            "text/plain":"txt","video/mp4":"mp4","video/webm":"webm","video/x-matroska":"mkv","audio/mpeg":"mp3"
        ]
        return map[m]
    }
    static func parseCD(_ header: String?) -> String? {
        guard let h = header, !h.isEmpty else { return nil }
        if let r = h.range(of: "filename*=", options: .caseInsensitive) {
            let tail = String(h[r.upperBound...]).split(separator: ";").first.map(String.init) ?? ""
            let parts = tail.components(separatedBy: "''")
            let raw = (parts.count == 2 ? parts[1] : tail).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if let d = raw.removingPercentEncoding, !d.isEmpty { return sanitize(d) }
        }
        if let r = h.range(of: "filename=", options: .caseInsensitive) {
            let raw = (String(h[r.upperBound...]).split(separator: ";").first.map(String.init) ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !raw.isEmpty { return sanitize(raw) }
        }
        return nil
    }
    static func resolveFilename(response: URLResponse?, url: URL?, fallback: String? = nil) -> String {
        let http = response as? HTTPURLResponse
        let mime = http?.value(forHTTPHeaderField: "Content-Type") ?? response?.mimeType
        var name = parseCD(http?.value(forHTTPHeaderField: "Content-Disposition")) ?? fallback ?? response?.suggestedFilename ?? url?.lastPathComponent ?? "Download"
        if name.isEmpty || name == "/" || name == "Unknown" { name = "Download" }
        name = sanitize(name)
        if (name as NSString).pathExtension.isEmpty, let ext = mimeExt(mime) { name += ".\(ext)" }
        return name
    }
    static func sanitize(_ raw: String) -> String {
        let s = raw.components(separatedBy: CharacterSet(charactersIn: "/\\?%*|\"<>:\n\r")).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        let clean: String = s.filter { !$0.isNewline && !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }
        guard !clean.isEmpty, clean != ".", clean != ".." else { return "Download" }
        let ext = (clean as NSString).pathExtension
        let suffix = !ext.isEmpty && ext.utf8.count <= 24 ? "." + ext : ""
        var stem = String(clean.dropLast(suffix.count).prefix(180))
        while stem.utf8.count + suffix.utf8.count > 220 { stem.removeLast() }
        return (stem.isEmpty ? "Download" : stem) + suffix
    }
    static func uniqueURL(in dir: URL, filename: String) -> URL {
        let clean = sanitize(filename), fm = FileManager.default
        let ext = (clean as NSString).pathExtension, base = (clean as NSString).deletingPathExtension
        var c = dir.appendingPathComponent(clean), n = 1
        while fm.fileExists(atPath: c.path) {
            c = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return c
    }
}

private enum AvPhotoSaver {
    static func save(fileURL: URL, fallback: UIImage? = nil, done: @escaping (Bool, String) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { done(false, "Photos access denied — enable in Settings") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                if PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL) == nil,
                   let img = fallback ?? UIImage(contentsOfFile: fileURL.path) {
                    PHAssetChangeRequest.creationRequestForAsset(from: img)
                }
            }) { ok, err in
                DispatchQueue.main.async { done(ok, ok ? "Saved to Photos gallery" : (err?.localizedDescription ?? "Save failed")) }
            }
        }
    }
}

private func avSnapRes(_ h: Int) -> Int {
    guard h >= 140 else { return 0 }
    if h >= 1900 { return 2160 }; if h >= 1300 { return 1440 }; if h >= 950 { return 1080 }
    if h >= 640 { return 720 }; if h >= 420 { return 480 }; if h >= 310 { return 360 }
    return 240
}
private func avFmtBytes(_ b: Int64) -> String {
    guard b > 0 else { return "0 KB" }
    let f = ByteCountFormatter(); f.allowedUnits = [.useKB, .useMB, .useGB]; f.countStyle = .file
    return f.string(fromByteCount: b)
}
    
private func avFmtSizeLine(_ item: AvDownloadItem) -> String {
    if item.downloadedBytes > 0 {
        let tot = item.totalBytes >= item.downloadedBytes ? avFmtBytes(item.totalBytes) : "..."
        return "\(avFmtBytes(item.downloadedBytes)) / \(tot)"
    }
    if item.totalBytes > 0 { return "0 KB / \(avFmtBytes(item.totalBytes))" }
    return item.progress > 0 ? "\(Int(item.progress * 100))% downloaded" : "Starting..."
}
private func avFmtSpeedLine(_ item: AvDownloadItem) -> String {
    if item.speedBytesPerSec > 0 { return "\(avFmtBytes(Int64(item.speedBytesPerSec)))/s" }
    return (item.downloadedBytes > 0 || item.progress > 0) ? "Calculating..." : "Connecting..."
}

private func avFmtDur(_ s: Double) -> String {
    guard s.isFinite, s >= 1 else { return "" }
    let t = Int(s), h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

private extension Color {
    init(avHex hex: String) {
        let c = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0; Scanner(string: c).scanHexInt64(&v)
        self.init(.sRGB, red: c.count == 6 ? Double((v >> 16) & 0xFF)/255 : 0.35, green: c.count == 6 ? Double((v >> 8) & 0xFF)/255 : 0.39, blue: c.count == 6 ? Double(v & 0xFF)/255 : 0.47, opacity: 1)
    }
}

private struct AvGlassMod: ViewModifier {
    var circle = false
    var dark = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder private func plate<S: InsettableShape>(_ shape: S) -> some View {
        ZStack {
            if opaque || contrast == .increased {
                shape.fill(Color(white: dark ? 0.10 : 0.20))
            } else {
                shape.fill(.regularMaterial)
                shape.fill(Color.black.opacity(dark ? 0.52 : 0.40))
            }
            shape.strokeBorder(AvDesign.edge, lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.16), radius: 7, y: 3)
    }

    func body(content: Content) -> some View {
        content.background {
            if circle { plate(Circle()) } else { plate(Capsule()) }
        }
    }
}
private extension View {
    func avDockTarget() -> some View {
        frame(maxWidth: .infinity).frame(height: 44).contentShape(Rectangle())
    }
    func avCapsule(_ dark: Bool = false) -> some View { modifier(AvGlassMod(circle: false, dark: dark)) }
    func avCircle(_ dark: Bool = false) -> some View { modifier(AvGlassMod(circle: true, dark: dark)) }
}

final class AvKeyboardObserver: ObservableObject {
    @Published var isVisible = false
    private var bag = Set<AnyCancellable>()
    init() {
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self?.isVisible = true } }.store(in: &bag)
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self?.isVisible = false } }.store(in: &bag)
    }
}

// MARK: - Ad & Pop-Up Blocker Engine

private final class AvAdBlockerEngine {
    static let shared = AvAdBlockerEngine()
    private var ruleList: WKContentRuleList?
    private var pending: [(WKContentRuleList?) -> Void] = []
    private var busy = false
    static let domains = [
        "doubleclick.net","googlesyndication.com","googleadservices.com","adservice.google.com","imasdk.googleapis.com",
        "pagead2.googlesyndication.com","google-analytics.com","googletagmanager.com","adnxs.com","adsrvr.org",
        "rubiconproject.com","pubmatic.com","openx.net","criteo.com","outbrain.com","taboola.com","mgid.com",
        "amazon-adsystem.com","moatads.com","spotxchange.com","teads.tv","springserve.com","innovid.com",
        "exoclick.com","exosrv.com","realsrv.com","juicyads.com","trafficjunky.net","trafficjunky.com",
        "trafficstars.com","adsterra.com","popads.net","popcash.net","propellerads.com","hilltopads.net",
        "adcash.com","clickadu.com","monetag.com","zeroredirect.com","highperformanceformat.com"
    ]
    static func isCaptchaURL(_ u: URL) -> Bool {
        let h = (u.host ?? "").lowercased(), p = u.path.lowercased()
        return h == "challenges.cloudflare.com" || h.hasSuffix(".challenges.cloudflare.com")
            || h == "hcaptcha.com" || h.hasSuffix(".hcaptcha.com")
            || h == "recaptcha.net" || h.hasSuffix(".recaptcha.net")
            || h == "arkoselabs.com" || h.hasSuffix(".arkoselabs.com")
            || p.hasPrefix("/cdn-cgi/") || p.contains("/recaptcha/")
    }
    static func isAdURL(_ u: URL) -> Bool {
        if isCaptchaURL(u) { return false }
        let a = u.absoluteString.lowercased(), h = (u.host ?? "").lowercased()
        if domains.contains(where: { h == $0 || h.hasSuffix("." + $0) }) { return true }
        return ["/pagead/","/ptracking","ad_type=","adunit","popunder","clickunder","preroll","vast.xml","vmap"].contains { a.contains($0) }
    }
    
    func prepare(_ done: @escaping (WKContentRuleList?) -> Void) {
        if let r = ruleList { done(r); return }
        pending.append(done); guard !busy else { return }; busy = true
        var rules: [[String: Any]] = Self.domains.map { d in
            ["trigger": ["url-filter": "^https?://([^/]+\\.)?\(d.replacingOccurrences(of: ".", with: "\\."))/.*", "load-type": ["third-party"]], "action": ["type": "block"]]
        }
        for f in ["^https?://.*youtube\\.com/(api/stats/ads|pagead/|ptracking|get_midroll_info).*", "^https?://.*(popunder|clickunder|adserver|vast\\.xml|vmap).*"] {
            rules.append(["trigger": ["url-filter": f], "action": ["type": "block"]])
        }
        rules.append(["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none", "selector": ".adsbygoogle,ins.adsbygoogle,iframe[src*='doubleclick'],iframe[src*='exoclick'],iframe[src*='juicyads'],iframe[src*='adsterra'],iframe[src*='popads'],[id^='google_ads_'],.ytp-ad-module,.ytp-ad-overlay-container,ytd-ad-slot-renderer,ytd-promoted-sparkles-web-renderer,#player-ads,#masthead-ad,.ad-banner,.video-ads,.vast-blocker"]])
        for allow in [
            "^https?://([^/]+\\.)?challenges\\.cloudflare\\.com/.*",
            "^https?://([^/]+\\.)?hcaptcha\\.com/.*",
            "^https?://([^/]+\\.)?recaptcha\\.net/.*",
            "^https?://([^/]+\\.)?arkoselabs\\.com/.*",
            "^https?://www\\.gstatic\\.com/recaptcha/.*"
        ] {
            rules.append(["trigger": ["url-filter": allow], "action": ["type": "ignore-previous-rules"]])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules), let json = String(data: data, encoding: .utf8) else { finish(nil); return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "AvengerAdRulesV10", encodedContentRuleList: json) { [weak self] l, _ in self?.finish(l) }
    }
    private func finish(_ l: WKContentRuleList?) {
        DispatchQueue.main.async { self.ruleList = l; self.busy = false; let c = self.pending; self.pending.removeAll(); c.forEach { $0(l) } }
    }
}

// MARK: - Injected Scripts

private enum AvScripts {
    static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
    private static let capGuard = "if(location.protocol==='about:'||/(^|\\.)(challenges\\.cloudflare\\.com|hcaptcha\\.com|arkoselabs\\.com|funcaptcha\\.com|recaptcha\\.net)$/i.test(location.hostname||'')||(location.pathname||'').indexOf('/cdn-cgi/')===0||(location.pathname||'').indexOf('/recaptcha/')!==-1)return;"

    static let fullscreenJS = "(function(){" + capGuard + #"""
    if(window.__avFS)return;window.__avFS=1;var oR=Element.prototype.requestFullscreen,oW=Element.prototype.webkitRequestFullscreen;try{Object.defineProperty(Document.prototype,'fullscreenEnabled',{get:function(){return true},configurable:true});Object.defineProperty(Document.prototype,'webkitFullscreenEnabled',{get:function(){return true},configurable:true})}catch(e){}function bv(r){var s=(r&&r.querySelectorAll)?r:document,vs=Array.from(s.querySelectorAll('video'));if(!vs.length&&s!==document)vs=Array.from(document.querySelectorAll('video'));var b=null,ms=-1;vs.forEach(function(v){var q=v.getBoundingClientRect(),a=q.width*q.height,ad=!!(v.closest&&v.closest('.ad-showing,.ad-interrupting,.video-ads')),sc=a+(!v.paused?2e6:0)-(ad?5e6:0);if(a>4e3&&sc>ms){ms=sc;b=v}});return b||vs[0]||null}function ef(el){var v=(el&&el.tagName==='VIDEO')?el:bv(el);if(v&&typeof v.webkitEnterFullscreen==='function'){try{v.webkitEnterFullscreen();return Promise.resolve()}catch(e){}}if(oR&&el){try{var p=oR.call(el);return p&&p.then?p:Promise.resolve()}catch(e){}}if(oW&&el){try{oW.call(el);return Promise.resolve()}catch(e){}}return Promise.resolve()}try{Element.prototype.requestFullscreen=function(){return ef(this)};Element.prototype.webkitRequestFullscreen=function(){return ef(this)}}catch(e){}window.__avengerEnterVideoFullscreen=function(){ef(document)};document.addEventListener('click',function(e){try{var t=e.target;if(!t||!t.closest||!t.closest('.ytp-fullscreen-button,.vjs-fullscreen-control,.jw-icon-fullscreen,.plyr__control[data-plyr="fullscreen"],button[aria-label*="full screen" i],button[title*="full screen" i],button[aria-label*="fullscreen" i]'))return;var v=bv(document);if(v&&typeof v.webkitEnterFullscreen==='function'){e.preventDefault();e.stopPropagation();e.stopImmediatePropagation();try{v.webkitEnterFullscreen()}catch(r){ef(v)}}}catch(r){}},true);setInterval(function(){if(document.hidden)return;document.querySelectorAll('video').forEach(function(v){v.setAttribute('playsinline','');v.setAttribute('webkit-playsinline','')});document.querySelectorAll('iframe').forEach(function(f){f.setAttribute('allowfullscreen','true');f.setAttribute('webkitallowfullscreen','true');var a=f.getAttribute('allow')||'';if(a.indexOf('fullscreen')<0)f.setAttribute('allow',a?a+'; fullscreen':'fullscreen; autoplay; picture-in-picture')})},1500)})();
    """#

    static let universalDLJS = "(function(){" + capGuard + #"""
    if(window.__avU)return;window.__avU=1;function p(x){try{window.webkit.messageHandlers.avengerVideo.postMessage(x)}catch(e){}}document.addEventListener('touchstart',function(e){try{var el=e.target,u='';while(el&&el!==document.body){if(el.tagName==='IMG'&&(el.currentSrc||el.src)){u=el.currentSrc||el.src;break}if(el.tagName==='PICTURE'){var i=el.querySelector('img');if(i&&(i.currentSrc||i.src)){u=i.currentSrc||i.src;break}}var bg=getComputedStyle(el).backgroundImage;if(bg&&bg.indexOf('url(')===0){var m=bg.match(/url\(["']?(.*?)["']?\)/);if(m&&m[1]&&m[1].indexOf('data:')!==0){u=m[1];break}}el=el.parentElement}p({type:'touchedImage',url:u?new URL(u,location.href).href:''})}catch(r){p({type:'touchedImage',url:''})}},{passive:true,capture:true});document.addEventListener('click',function(e){var a=e.target.closest&&e.target.closest('a[href]');if(a&&/^(blob|data):/i.test(a.href)&&!a.hasAttribute('download'))a.setAttribute('download','')},true);window.__avSetOverlaysVisible=function(vis){var w=document.getElementById('__avenger_floating_dl_wrap');if(w)w.style.visibility=vis?'visible':'hidden'}})();
    """#

    static let popUpJS = "(function(){" + capGuard + #"""
    // Prevent a failed window.open from falling back to the current page.
    const nativeOpen = window.open;
    window.open = function(raw, target, features) {
        if (!raw || /^_(self|top|parent)$/i.test(target || '')) return nativeOpen.apply(window, arguments);
        let url;
        try { url = new URL(String(raw), document.baseURI); } catch (_) { return null; }
        if (!/^https?:$/.test(url.protocol)) return nativeOpen.apply(window, arguments);
        if (navigator.userActivation && !navigator.userActivation.isActive) return null;
        nativeOpen.call(window, url.href, '_blank', features);
        return {closed:true, focus(){}, blur(){}, close(){}, location:{href:''}};
    };
    document.addEventListener('click', function(event) {
        const link = event.target.closest && event.target.closest('a[href]');
        if (!event.isTrusted || !link || link.hasAttribute('download') ||
            !/^https?:$/.test(link.protocol) || link.hostname === location.hostname) return;
        const style = getComputedStyle(link), rect = link.getBoundingClientRect();
        if (!['fixed','absolute'].includes(style.position) ||
            rect.width < innerWidth * .7 || rect.height < innerHeight * .5 ||
            !(Number(style.opacity) < .15 || (style.backgroundColor === 'rgba(0, 0, 0, 0)' &&
              !link.textContent.trim() && !link.children.length))) return;
        event.preventDefault();
        event.stopImmediatePropagation();
        nativeOpen.call(window, link.href, '_blank');
        link.style.pointerEvents = 'none';
    }, true);
    })();
    """#

    static let adBlockJS = "(function(){" + capGuard + #"""
    if(window.__avA)return;window.__avA=1;function n(){try{window.webkit.messageHandlers.avengerVideo.postMessage({type:'blockedAd'})}catch(e){}}var s=document.createElement('style');s.textContent='.adsbygoogle,ins.adsbygoogle,[id^="google_ads_"],.ytp-ad-module,.ytp-ad-overlay-container,ytd-ad-slot-renderer,ytd-promoted-sparkles-web-renderer,#player-ads,#masthead-ad,.ad-banner,.video-ads,.vast-blocker,iframe[src*="doubleclick"],iframe[src*="exoclick"],iframe[src*="juicyads"],iframe[src*="adsterra"],iframe[src*="popads"]{display:none!important;visibility:hidden!important;height:0!important}';(document.head||document.documentElement).appendChild(s);setInterval(function(){if(document.hidden)return;try{['.ytp-ad-skip-button','.ytp-ad-skip-button-modern','.ytp-skip-ad-button','button[class*="skip-ad"]','.videoAdUiSkipButton'].forEach(function(sel){document.querySelectorAll(sel).forEach(function(b){if(b&&b.offsetParent!==null){b.click();n()}})});var y=document.querySelector('.html5-video-player.ad-showing,.html5-video-player.ad-interrupting');if(y){var v=y.querySelector('video');if(v){v.muted=true;if(isFinite(v.duration)&&v.duration>0)v.currentTime=v.duration;else v.playbackRate=16;n()}}var m=document.querySelector('ytd-enforcement-message-view-model');if(m){var d=m.closest('tp-yt-paper-dialog');if(d)d.remove();var mv=document.querySelector('video');if(mv&&mv.paused)mv.play().catch(function(){})}}catch(e){}},500)})();
    """#

    static let snifferJS = "(function(){" + capGuard + #"""
    if(window.__avS)return;window.__avS=1;var sn=new Set();window.__avClearSeen=function(){sn.clear()};var ad=['doubleclick','googlesyndication','googleadservices','imasdk','exoclick','exosrv','juicyads','trafficjunky','popads','propellerads','adsterra','hilltopads','adcash','clickadu','monetag','spotx','springserve','innovid','teads','vast','vpaid','vmap','preroll','pre-roll','midroll','outstream','adserver','adtag','adunit','pagead','/ads/','_ad.','-ad.','sponsor','ctier='];function ia(u,d,f){if(f)return true;var l=String(u||'').toLowerCase();for(var i=0;i<ad.length;i++)if(l.indexOf(ad[i])>-1)return true;return d&&d>0&&d<25}function p(x){try{window.webkit.messageHandlers.avengerVideo.postMessage(x)}catch(e){}}function ab(u){try{return new URL(u,location.href).href}catch(e){return u}}function qg(l){return l.indexOf('2160')>-1||l.indexOf('4k')>-1?'2160p':l.indexOf('1440')>-1?'1440p':l.indexOf('1080')>-1?'1080p':l.indexOf('720')>-1?'720p':l.indexOf('480')>-1?'480p':l.indexOf('360')>-1?'360p':l.indexOf('240')>-1?'240p':'Direct Video'}function rp(u,q,f,t,sz,d,fa){if(!u||u.indexOf('blob:')===0||u.indexOf('data:')===0)return;var dv=(typeof d==='number'&&isFinite(d)&&d>0)?d:0,sv=(typeof sz==='number'&&isFinite(sz)&&sz>0)?sz:0;if(sn.has(u)&&dv===0&&sv===0)return;sn.add(u);p({type:'stream',url:u,quality:q||'Direct Video',format:f||'MP4',title:t||document.title||'Video',referer:location.href,size:sv,duration:dv,isAd:ia(u,dv,fa)})}function cl(r){if(!r||typeof r!=='string'||r.indexOf('blob:')===0||r.indexOf('data:')===0)return null;var a=ab(r),l=a.toLowerCase();if(l.indexOf('.m3u8')>-1||l.indexOf('format=m3u8')>-1)return{url:a,format:'HLS',quality:'Auto (HLS)'};if(l.indexOf('.mp4')>-1||l.indexOf('mime=video%2fmp4')>-1||l.indexOf('mime=video/mp4')>-1)return{url:a,format:'MP4',quality:qg(l)};if(l.indexOf('.mkv')>-1)return{url:a,format:'MKV',quality:qg(l)};if(l.indexOf('.webm')>-1||l.indexOf('mime=video%2fwebm')>-1)return{url:a,format:'WEBM',quality:qg(l)};if(l.indexOf('.mov')>-1||l.indexOf('.m4v')>-1)return{url:a,format:'MP4',quality:qg(l)};return null}function yt(d){try{if(!d||!d.streamingData)return;var t=(d.videoDetails&&d.videoDetails.title)||document.title||'Video',du=(d.videoDetails&&d.videoDetails.lengthSeconds)?parseFloat(d.videoDetails.lengthSeconds):0;if(d.streamingData.hlsManifestUrl)rp(d.streamingData.hlsManifestUrl,'Auto (HLS)','HLS',t,0,du,false);(d.streamingData.formats||[]).forEach(function(f){if(f&&f.url)rp(f.url,f.qualityLabel||(f.height?f.height+'p':'MP4'),'MP4',t,parseInt(f.contentLength||'0',10),du,false)});(d.streamingData.adaptiveFormats||[]).forEach(function(f){if(f&&f.url&&f.mimeType&&f.mimeType.indexOf('video/mp4')>-1)rp(f.url,f.qualityLabel||(f.height?f.height+'p':'HD'),'MP4',t,parseInt(f.contentLength||'0',10),du,false)})}catch(e){}}window.__avReport=rp;window.__avClassify=cl;window.__avPost=p;window.__avYT=yt;var of=window.fetch;if(of)window.fetch=function(){var a=arguments;try{var u=typeof a[0]==='string'?a[0]:(a[0]&&a[0].url)||'',m=cl(u);if(m)rp(m.url,m.quality,m.format,document.title,0,0,false)}catch(e){}return of.apply(this,a).then(function(r){try{var ru=r.url||'',lr=ru.toLowerCase(),ct=(r.headers&&r.headers.get('content-type')||'').toLowerCase(),c=parseInt((r.headers&&r.headers.get('content-length'))||'0',10)||0;if(ct.indexOf('mpegurl')>-1||lr.indexOf('.m3u8')>-1)rp(ru,'Auto (HLS)','HLS',document.title,c,0,false);else if(ct.indexOf('video/')>-1)rp(ru,qg(lr),ct.indexOf('webm')>-1?'WEBM':ct.indexOf('matroska')>-1?'MKV':'MP4',document.title,c,0,false);else if(lr.indexOf('/youtubei/v1/player')>-1)r.clone().json().then(yt).catch(function(){});else if(c<2e5&&/(playlist|master|manifest|hls|index)/.test(lr))r.clone().text().then(function(t){if(t&&t.indexOf('#EXTM3U')===0)rp(ru,'Auto (HLS)','HLS',document.title,0,0,false)}).catch(function(){})}catch(e){}return r})};var oo=XMLHttpRequest.prototype.open,os=XMLHttpRequest.prototype.send;XMLHttpRequest.prototype.open=function(m,u){this.__u=u;try{var c=cl(u);if(c)rp(c.url,c.quality,c.format,document.title,0,0,false)}catch(e){}return oo.apply(this,arguments)};XMLHttpRequest.prototype.send=function(){this.addEventListener('load',function(){try{var u=this.responseURL||this.__u||'',lu=u.toLowerCase(),ct=(this.getResponseHeader('content-type')||'').toLowerCase(),c=parseInt(this.getResponseHeader('content-length')||'0',10)||0;if(ct.indexOf('mpegurl')>-1)rp(u,'Auto (HLS)','HLS',document.title,c,0,false);else if(ct.indexOf('video/')>-1)rp(u,qg(lu),ct.indexOf('matroska')>-1?'MKV':'MP4',document.title,c,0,false);else if(lu.indexOf('/youtubei/v1/player')>-1&&this.responseText)yt(JSON.parse(this.responseText));else if(typeof this.responseText==='string'&&this.responseText.indexOf('#EXTM3U')===0)rp(u,'Auto (HLS)','HLS',document.title,0,0,false)}catch(e){}});return os.apply(this,arguments)}})();
    """#

    static let videoOverlayJS = "(function(){" + capGuard + #"""
    if(window.__avO)return;window.__avO=1;var wid='__avenger_floating_dl_wrap',av=null;function ia(v){try{return!!(v.closest&&v.closest('.ad-showing,.ad-interrupting,.video-ads,[class*="preroll"],[id*="preroll"],[class*="vast-"]'))}catch(e){return false}}function ip(v){try{var cs=getComputedStyle(v);if(cs.display==='none'||cs.visibility==='hidden'||parseFloat(cs.opacity)<0.1)return false;var r=v.getBoundingClientRect();if(r.width<180||r.height<100||r.bottom<=40||r.top>=innerHeight-40)return false;var d=(v.duration&&isFinite(v.duration))?v.duration:0;if(v.muted&&v.loop&&!v.controls&&(d===0||d<18))return false;return(v.videoWidth>=160&&v.videoHeight>=90)||((v.readyState>=2||v.currentTime>0||!v.paused)&&!!(v.currentSrc||v.src||v.querySelector('source[src]')))}catch(e){return false}}function sc(){try{if(window.ytInitialPlayerResponse&&window.__avYT)window.__avYT(window.ytInitialPlayerResponse)}catch(e){}try{if(performance&&performance.getEntriesByType)performance.getEntriesByType('resource').slice(-60).forEach(function(e){var m=e&&e.name&&window.__avClassify?window.__avClassify(e.name):null;if(m&&window.__avReport)window.__avReport(m.url,m.quality,m.format,document.title,e.decodedBodySize||e.encodedBodySize||e.transferSize||0,0,false)})}catch(e){}var b=null,ms=-1;Array.from(document.querySelectorAll('video')).forEach(function(v){try{var d=(v.duration&&isFinite(v.duration))?v.duration:0,ab=ia(v),sr=[];if(v.currentSrc)sr.push({s:v.currentSrc,l:v.videoHeight?v.videoHeight+'p':''});if(v.src)sr.push({s:v.src,l:v.videoHeight?v.videoHeight+'p':''});v.querySelectorAll('source').forEach(function(x){if(x.src)sr.push({s:x.src,l:x.getAttribute('label')||x.getAttribute('size')||''})});sr.forEach(function(it){if(it.s&&it.s.indexOf('blob:')!==0&&window.__avReport){var c=window.__avClassify?window.__avClassify(it.s):null;window.__avReport(it.s,it.l||(c?c.quality:'Direct Video'),c?c.format:(it.s.toLowerCase().indexOf('.m3u8')>-1?'HLS':'MP4'),document.title,0,d,ab)}});if(ip(v)){var r=v.getBoundingClientRect(),q=(r.width*r.height)+(!v.paused?2e6:0)+(d>=30?3e6:0)-(ab?6e6:0);if(q>ms){ms=q;b=v}}}catch(e){}});av=b;if(window.top===window)rb(b)}window.__avengerResetAndRescan=function(){if(window.__avClearSeen)window.__avClearSeen();sc();document.querySelectorAll('iframe').forEach(function(f){try{f.contentWindow.postMessage({__avRescan:true},'*')}catch(e){}})};addEventListener('message',function(e){if(e&&e.data&&e.data.__avRescan)window.__avengerResetAndRescan()});function mb(h,t,c){var b=document.createElement('button');b.type='button';b.title=t;b.innerHTML=h;b.style.cssText='display:inline-flex;align-items:center;justify-content:center;'+(c?'width:32px;height:32px;font-size:14px;':'padding:6px 13px;font-size:13px;')+'border-radius:999px;border:1px solid rgba(255,255,255,0.45);background:rgba(15,23,42,0.84);backdrop-filter:blur(10px);-webkit-backdrop-filter:blur(10px);color:#fff;font-family:-apple-system,sans-serif;font-weight:700;box-shadow:0 4px 16px rgba(0,0,0,0.45);cursor:pointer';return b}function eb(){var w=document.getElementById(wid);if(w)return w;w=document.createElement('div');w.id=wid;w.style.cssText='position:fixed;z-index:2147483647;display:none;align-items:center;gap:6px;user-select:none';var dl=mb('<span style="font-size:14px;margin-right:4px">&#8595;</span>Download','Download Video',false);dl.addEventListener('click',function(e){e.preventDefault();e.stopPropagation();sc();if(window.__avPost)window.__avPost({type:'openPicker',title:document.title||'Video',videoHeight:(av&&av.videoHeight)||0,activeSrc:(av&&(av.currentSrc||av.src))||'',activeDuration:(av&&isFinite(av.duration))?av.duration:0})},true);var rf=mb('&#8635;','Refresh video (skip ad)',true);rf.addEventListener('click',function(e){e.preventDefault();e.stopPropagation();rf.innerHTML='&#10003;';if(window.__avPost)window.__avPost({type:'clearStreams'});setTimeout(function(){window.__avengerResetAndRescan();setTimeout(function(){rf.innerHTML='&#8635;'},650)},120)},true);var fs=mb('&#9974;','Full-Screen Video',true);fs.addEventListener('click',function(e){e.preventDefault();e.stopPropagation();if(window.__avengerEnterVideoFullscreen)window.__avengerEnterVideoFullscreen()},true);w.appendChild(dl);w.appendChild(rf);w.appendChild(fs);(document.body||document.documentElement).appendChild(w);return w}function rb(v){var w=eb();if(!v||document.fullscreenElement||document.webkitFullscreenElement){w.style.display='none';return}var r=v.getBoundingClientRect();w.style.top=(r.top<46?Math.max(8,r.top+10):Math.max(8,r.top-38))+'px';w.style.right=Math.max(10,innerWidth-r.right+10)+'px';w.style.display='inline-flex'}var queued=false;function schedule(){if(queued||document.hidden)return;queued=true;setTimeout(function(){queued=false;if(!document.hidden)sc()},120)}setInterval(function(){if(!document.hidden&&document.querySelector("video"))schedule()},4000);addEventListener("scroll",schedule,{passive:true});document.addEventListener("visibilitychange",schedule);document.addEventListener("play",schedule,true);document.addEventListener("canplay",schedule,true);document.addEventListener("loadedmetadata",schedule,true);schedule()})();
    """#

    static let darkOnJS = "(function(){" + capGuard + #"""
    if(document.getElementById('av-dk'))return;function dk(el){if(!el)return null;var bg=getComputedStyle(el).backgroundColor||'';if(!bg||bg==='transparent'||/rgba\([^)]*,\s*0(\.0+)?\s*\)/i.test(bg))return null;var m=bg.match(/\d+/g);if(!m||m.length<3)return null;return(0.299*+m[0]+0.587*+m[1]+0.114*+m[2])<120}var d=dk(document.body);if(d===null)d=dk(document.documentElement);if(d===true)return;var s=document.createElement('style');s.id='av-dk';s.textContent='html{filter:invert(1) hue-rotate(180deg)!important;background:#121212!important}img,video,picture,canvas,iframe,#__avenger_floating_dl_wrap{filter:invert(1) hue-rotate(180deg)!important}picture img,video *,#__avenger_floating_dl_wrap *{filter:none!important}';(document.head||document.documentElement).appendChild(s)})();
    """#
    static let darkOffJS = "var el=document.getElementById('av-dk');if(el)el.remove();"
}

// MARK: - Video Validation & Local TS Server

private enum AvContainer { case mp4, mpegTS, webm, invalidHTML, unknown }

private enum AvMediaValidator {
    static func inspect(_ data: Data) -> AvContainer {
        guard data.count >= 12 else { return .unknown }
        let b = [UInt8](data.prefix(512))
        if let s = String(bytes: b.prefix(128), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           s.hasPrefix("<!doctype") || s.hasPrefix("<html") || s.hasPrefix("<?xml") || s.hasPrefix("{") || s.contains("<title>") { return .invalidHTML }
        if b.count >= 8, let box = String(bytes: b[4..<8], encoding: .ascii), ["ftyp","moov","mdat","styp","free","wide"].contains(box) { return .mp4 }
        if b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3 { return .webm }
        return tsOffset(b) != nil ? .mpegTS : .unknown
    }
    static func inspectFile(_ url: URL) -> AvContainer {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return .unknown }; defer { try? fh.close() }
        return inspect((try? fh.read(upToCount: 1024)) ?? Data())
    }
    static func tsOffset(_ b: [UInt8]) -> Int? {
        if b.count >= 377 { for i in 0...min(256, b.count - 377) where b[i] == 0x47 && b[i + 188] == 0x47 && b[i + 376] == 0x47 { return i } }
        else if b.count >= 189 { for i in 0...min(64, b.count - 189) where b[i] == 0x47 && b[i + 188] == 0x47 { return i } }
        else if b.first == 0x47 { return 0 }
        return nil
    }
    static func cleanSeg(_ data: Data) -> Data {
        guard data.count >= 377 else { return data }
        let h = [UInt8](data.prefix(640))
        if h.count >= 8, let box = String(bytes: h[4..<8], encoding: .ascii), ["ftyp","styp","moof","sidx"].contains(box) { return data }
        if let off = tsOffset(h), off > 0 { return data.subdata(in: off..<data.count) }
        return data
    }
    static func isBadMime(_ m: String?) -> Bool {
        guard let l = m?.lowercased(), !l.isEmpty else { return false }
        return l.contains("text/html") || l.contains("xhtml") || l.contains("json") || l.contains("javascript") || l.contains("text/css")
    }
}

private final class AvLocalTSServer {
    private let q = DispatchQueue(label: "av.ts")
    private var listener: NWListener?
    private var fileURL: URL?
    private var size: Int64 = 0
    func start(for url: URL) -> URL? {
        stop(); fileURL = url; size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        guard size > 0, let l = try? NWListener(using: .tcp, on: .any) else { return nil }; listener = l
        let sem = DispatchSemaphore(value: 0); var port: UInt16?
        l.stateUpdateHandler = { if case .ready = $0 { port = l.port?.rawValue; sem.signal() } else if case .failed = $0 { sem.signal() } else if case .cancelled = $0 { sem.signal() } }
        l.newConnectionHandler = { [weak self] in self?.handle($0) }; l.start(queue: q); _ = sem.wait(timeout: .now() + 1.5)
        guard let p = port else { stop(); return nil }; return URL(string: "http://127.0.0.1:\(p)/p.m3u8")
    }
    func stop() { listener?.cancel(); listener = nil }; deinit { stop() }
    private func handle(_ c: NWConnection) {
        c.start(queue: q)
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] d, _, _, e in
            guard let self = self, e == nil, let d = d, let txt = String(data: d, encoding: .utf8) else { c.cancel(); return }
            let lines = txt.components(separatedBy: "\r\n"), path = (lines.first ?? "").split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            if path.contains("p.m3u8") {
                let body = Data("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:14400\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:14400.0,\ns.ts\n#EXT-X-ENDLIST\n".utf8)
                var r = Data("HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8); r.append(body)
                c.send(content: r, completion: .contentProcessed { _ in c.cancel() })
            } else if path.contains("s.ts") {
                self.sendTS(c, range: lines.first { $0.lowercased().hasPrefix("range:") })
            } else {
                c.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
    }
    private func sendTS(_ c: NWConnection, range: String?) {
        guard let u = fileURL, let fh = try? FileHandle(forReadingFrom: u) else { c.cancel(); return }
        var s: Int64 = 0, e: Int64 = max(0, size - 1), part = false
        if let r = range, let eq = r.firstIndex(of: "=") {
            let b = r[r.index(after: eq)...].trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
            if b.count == 2 { if let sv = Int64(b[0]) { s = min(sv, max(0, size - 1)); part = true }; if let ev = Int64(b[1]) { e = min(ev, max(0, size - 1)) } }
        }
        let len = max(0, e - s + 1)
        let hdr = part ? "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp2t\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(s)-\(e)/\(size)\r\nContent-Length: \(len)\r\nConnection: close\r\n\r\n" : "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nAccept-Ranges: bytes\r\nContent-Length: \(len)\r\nConnection: close\r\n\r\n"
        do { try fh.seek(toOffset: UInt64(s)) } catch { try? fh.close(); c.cancel(); return }
        c.send(content: Data(hdr.utf8), completion: .contentProcessed { [weak self] err in if err != nil { try? fh.close(); c.cancel() } else { self?.pump(fh, rem: len, c) } })
    }
    private func pump(_ fh: FileHandle, rem: Int64, _ c: NWConnection) {
        if rem <= 0 { try? fh.close(); c.cancel(); return }
        guard let chunk = try? fh.read(upToCount: Int(min(rem, 262_144))), !chunk.isEmpty else { try? fh.close(); c.cancel(); return }
        let next = rem - Int64(chunk.count)
        c.send(content: chunk, completion: .contentProcessed { [weak self] err in if err != nil || next <= 0 { try? fh.close(); c.cancel() } else { self?.pump(fh, rem: next, c) } })
    }
}

// MARK: - Download Engine (IDM Dynamic + Single-Stream Fallback + Background + WKDownload + Blobs)

private enum AvDLError: LocalizedError {
    case http(Int), bad(String), encrypted, noSegs
    var errorDescription: String? {
        switch self {
        case .http(410): return "HTTP 410 (Link expired). Tap Refresh."
        case .http(403): return "HTTP 403 (Blocked). Tap Refresh or Resume."
        case .http(let c): return "Server returned HTTP \(c)"
        case .bad(let m): return m
        case .encrypted: return "DRM/AES encrypted stream cannot be downloaded."
        case .noSegs: return "No video segments found."
        }
    }
    var isBlock: Bool { if case .http(let c) = self { return [401,403,410,429,503].contains(c) }; if case .bad = self { return true }; return false }
}

private func avIsNetErr(_ e: Error) -> Bool {
    let ns = e as NSError; guard ns.domain == NSURLErrorDomain else { return false }
    return [NSURLErrorNotConnectedToInternet,NSURLErrorNetworkConnectionLost,NSURLErrorTimedOut,NSURLErrorCannotConnectToHost,NSURLErrorCannotFindHost,NSURLErrorDNSLookupFailed,NSURLErrorDataNotAllowed,NSURLErrorSecureConnectionFailed].contains(ns.code)
}

private struct AvBypass {
    enum Ref { case full, root, none }
    let name: String, ua: String, ref: Ref, origin: Bool, secFetch: Bool, cookies: Bool
    static func all(_ ua: String) -> [AvBypass] {
        [.init(name: "Browser Direct", ua: ua, ref: .full, origin: true, secFetch: true, cookies: true),
         .init(name: "Origin Bypass", ua: ua, ref: .root, origin: false, secFetch: false, cookies: true),
         .init(name: "Mobile UA", ua: AvScripts.mobileUA, ref: .root, origin: false, secFetch: false, cookies: true),
         .init(name: "Clean Direct", ua: AvScripts.desktopUA, ref: .none, origin: false, secFetch: false, cookies: false)]
    }
}

private final class AvStreamWriter: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var fileURL: URL?, fh: FileHandle?, session: URLSession?, cont: CheckedContinuation<Void, Error>?
    private var validator: String?
    private var offset: Int64 = 0, written: Int64 = 0, expected: Int64 = 0, lastBytes: Int64 = 0
    private var lastTime = Date(), checked = false, done = false, customErr: Error?, cb: ((Int64, Int64, Double) -> Void)?

    func stream(_ base: URLRequest, to url: URL, cb: @escaping (Int64, Int64, Double) -> Void) async throws {
        fileURL = url; self.cb = cb; done = false; customErr = nil
        let marker = url.appendingPathExtension("etag")
        validator = try? String(contentsOf: marker, encoding: .utf8)
        let sz: Int64 = validator == nil ? 0 : ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0)
        offset = sz; written = sz; lastBytes = sz; checked = sz > 0; lastTime = Date()
        var req = base
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if sz > 0 { req.setValue(validator, forHTTPHeaderField: "If-Range"); req.setValue("bytes=\(sz)-", forHTTPHeaderField: "Range") }
        let cfg = URLSessionConfiguration.ephemeral; cfg.timeoutIntervalForRequest = 25; cfg.timeoutIntervalForResource = 3600; cfg.waitsForConnectivity = false
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil); session = s
        let transfer = s.dataTask(with: req)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.lock()
                guard !done, !Task.isCancelled else {
                    lock.unlock()
                    s.invalidateAndCancel()
                    c.resume(throwing: CancellationError())
                    return
                }
                cont = c
                lock.unlock()
                transfer.resume()
            }
        } onCancel: { transfer.cancel() }
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive resp: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let h = resp as? HTTPURLResponse else { completionHandler(.cancel); return }
        if AvMediaValidator.isBadMime(h.value(forHTTPHeaderField: "Content-Type") ?? resp.mimeType) {
            lock.lock(); customErr = AvDLError.bad("Server sent HTML instead of video."); lock.unlock(); completionHandler(.cancel); return
        }
        lock.lock()
        defer { lock.unlock() }
        guard let u = fileURL else { completionHandler(.cancel); return }
        let marker = u.appendingPathExtension("etag")
        let tag = h.value(forHTTPHeaderField: "ETag")
        do {
            switch h.statusCode {
            case 206:
                guard offset > 0, let validator, tag == validator,
                      let total = AvPolicy.completeRange(h.value(forHTTPHeaderField: "Content-Range"),
                                                         offset: offset, length: h.expectedContentLength) else {
                    throw AvDLError.http(206)
                }
                let handle = try FileHandle(forWritingTo: u)
                fh = handle
                guard try handle.seekToEnd() == UInt64(offset) else { throw AvDLError.http(206) }
                expected = total
            case 200:
                if FileManager.default.fileExists(atPath: marker.path) { try FileManager.default.removeItem(at: marker) }
                try Data().write(to: u, options: .atomic)
                fh = try FileHandle(forWritingTo: u)
                offset = 0; written = 0; lastBytes = 0; checked = false
                expected = max(0, h.expectedContentLength)
                if let tag, tag.hasPrefix("\""), tag.hasSuffix("\"") {
                    try? tag.write(to: marker, atomically: true, encoding: .utf8)
                }
            default:
                throw AvDLError.http(h.statusCode)
            }
            completionHandler(.allow)
        } catch {
            if h.statusCode == 416 || h.statusCode == 206 { try? FileManager.default.removeItem(at: marker) }
            customErr = error
            completionHandler(.cancel)
        }
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if !checked { checked = true; if AvMediaValidator.inspect(data) == .invalidHTML { customErr = AvDLError.bad("Server returned HTML page."); lock.unlock(); dataTask.cancel(); return } }
        do { try fh?.write(contentsOf: data) } catch { lock.unlock(); dataTask.cancel(); finish(error); return }
        written += Int64(data.count); let now = Date(), dt = now.timeIntervalSince(lastTime)
        var emit = false, spd = 0.0
        if dt >= 0.25 { spd = Double(max(0, written - lastBytes)) / dt; lastTime = now; lastBytes = written; emit = true }
        let w = written, e = expected, f = cb; lock.unlock(); if emit { f?(w, e, spd) }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) { lock.lock(); let c = customErr; lock.unlock(); finish(c ?? err) }
    private func finish(_ err: Error?) {
        lock.lock(); if done { lock.unlock(); return }; done = true
        var failure = err
        do { try fh?.close() } catch { failure = error }
        fh = nil
        if failure == nil && (written == 0 || (expected > 0 && written != expected)) {
            failure = URLError(.networkConnectionLost)
        }
        let c = cont; cont = nil; let s = session; session = nil; lock.unlock(); s?.finishTasksAndInvalidate()
        if let e = failure { c?.resume(throwing: e) } else { c?.resume(returning: ()) }
    }
}

// Keep the session and all UI progress updates on one actor. AVFoundation
// performs the actual encoding asynchronously.
@MainActor
private final class AvVideoExport {
    private let session: AVAssetExportSession

    init?(input: URL, preset: String) {
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: input), presetName: preset) else { return nil }
        self.session = session
        session.shouldOptimizeForNetworkUse = true
    }

    func run(to output: URL, progress: @escaping @MainActor (Double) -> Void) async -> Bool {
        guard !Task.isCancelled else { return false }
        let monitor = Task { @MainActor in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                progress(Double(session.progress))
            }
        }
        defer { monitor.cancel() }
        if #available(iOS 18.0, *) {
            do {
                try await session.export(to: output, as: .mp4)
                return !Task.isCancelled
            } catch { return false }
        }
        return await legacyExport(to: output)
    }

    private func legacyExport(to output: URL) async -> Bool {
        session.outputURL = output
        session.outputFileType = .mp4
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return false }
            return await withCheckedContinuation { continuation in
                session.exportAsynchronously { [self] in
                    Task { @MainActor in
                        continuation.resume(returning: self.session.status == .completed)
                    }
                }
            }
        } onCancel: { [self] in
            // Only the export completion callback resumes the continuation.
            Task { @MainActor in self.session.cancelExport() }
        }
    }
}

final class AvDownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate, WKDownloadDelegate {
    @Published var items: [AvDownloadItem] = [] {
        didSet {
            if oldValue.map({ $0.status }) != items.map({ $0.status }) {
                save()
                scheduleQueue()
            } else if Date().timeIntervalSince(lastSave) > 2 { save() }
        }
    }
    private var lastSave = Date.distantPast
    private var scheduled = false
    private var onWiFi = false
    private var pathReady = false
    @Published var limit = max(1, min(6, UserDefaults.standard.object(forKey: "transfer.limit") as? Int ?? 3)) {
        didSet { UserDefaults.standard.set(limit, forKey: "transfer.limit"); scheduleQueue() }
    }
    @Published var wifiOnly = UserDefaults.standard.bool(forKey: "transfer.wifi") {
        didSet {
            UserDefaults.standard.set(wifiOnly, forKey: "transfer.wifi")
            if wifiOnly {
                for item in items where item.managed && item.status == .downloading {
                    pause(item.id)
                    resume(item.id)
                }
            }
            scheduleQueue()
        }
    }
    private var connectionBudget: Int {
        let path = monitor.currentPath
        return path.isConstrained ? 2 : (path.isExpensive ? 3 : 6)
    }
    func canRelease(_ view: WKWebView?) -> Bool {
        guard let view else { return false }
        if pending?.store === view.configuration.websiteDataStore { return false }
        return wkDLs.isEmpty && !items.contains { $0.engine == .wkDownload && $0.status == .downloading }
    }
    private func scheduleQueue() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.drainQueue()
        }
    }
    private func drainQueue() {
        guard !reconciling, pathReady, isOnline, !wifiOnly || onWiFi else { return }
        let running = items.filter { $0.managed && [.downloading, .merging, .converting].contains($0.status) }.count
        let queue = items.reversed().filter { $0.status == .queued && videoTasks[$0.id] == nil && ($0.wifiRequired != true || onWiFi) }
        for item in queue.prefix(max(0, limit - running)) { launch(item.id) }
    }
    func prioritize(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id && $0.status == .queued }) else { return }
        var updated = items
        let first = updated.remove(at: index)
        updated.append(first)
        items = updated
        save()
        scheduleQueue()
    }
    func reservedName(_ name: String, excluding: UUID? = nil) -> String {
        let taken = Set(items.filter { $0.id != excluding }.map { $0.localFileName.lowercased() })
        let base = AvFile.uniqueURL(in: dlDir, filename: name)
        var url = base
        var n = 1
        while taken.contains(url.lastPathComponent.lowercased()) || FileManager.default.fileExists(atPath: url.path) {
            let suffix = base.pathExtension.isEmpty ? "" : "." + base.pathExtension
            url = dlDir.appendingPathComponent(base.deletingPathExtension().lastPathComponent + " (\(n))" + suffix)
            n += 1
        }
        return url.lastPathComponent
    }
    // Called synchronously on the main queue. moveItem fails if another writer won the name.
    private func publish(_ file: URL, item: AvDownloadItem) throws {
        guard let i = items.firstIndex(where: { $0.id == item.id }),
              [.downloading, .merging, .converting].contains(items[i].status) else { throw CancellationError() }
        var name = item.localFileName
        if item.engine == .video && !file.pathExtension.isEmpty {
            name = (name as NSString).deletingPathExtension + "." + file.pathExtension
        }
        let dest = dlDir.appendingPathComponent(reservedName(name, excluding: item.id))
        try FileManager.default.moveItem(at: file, to: dest)
        var updated = items[i]
        updated.localFileName = dest.lastPathComponent
        if item.engine != .video { updated.title = dest.lastPathComponent }
        let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        updated.downloadedBytes = Int64(size)
        updated.totalBytes = Int64(size)
        updated.progress = 1
        updated.speedBytesPerSec = 0
        updated.statusNote = nil
        updated.errorMessage = nil
        updated.status = .completed
        if privateStores[item.id] != nil {
            updated.sourceURL = ""
            updated.refererURL = ""
            privateStores[item.id] = nil
            privateResume[item.id] = nil
        }
        items[i] = updated
        completed(updated.id)
    }

    @Published var pending: AvPendingDownload?
    @Published var extracting = false
    @Published var extractionMessage: String?
    @Published var cellular = false
    private var awaitingWK: [ObjectIdentifier: (WKDownload, String, WKWebsiteDataStore)] = [:]
    private var lastRequest = Date.distantPast
    var freeBytes: Int64 {
        (try? dlDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? -1
    }

    func ask(_ request: AvPendingDownload) {
        guard pending == nil, Date().timeIntervalSince(lastRequest) > 0.8 else {
            request.answer?.finish(nil)
            return
        }
        lastRequest = Date()
        pending = request
    }

    func reviewWK(_ download: WKDownload, referer: String, store: WKWebsiteDataStore) {
        awaitingWK[ObjectIdentifier(download)] = (download, referer, store)
        download.delegate = self
    }

    private func classify(_ index: Int) {
        let item = items[index]
        let url = fileURL(for: item)
        guard item.status == .completed, url.lastPathComponent == item.localFileName,
              let ext = AvSignature.extensionForFile(url) else { return }
        applySignature(ext, at: index, url: url)
    }

    private func applySignature(_ ext: String, at index: Int, url: URL) {
        var item = items[index]
        let original = url.pathExtension.lowercased()
        let office = ["docx","xlsx","pptx","pages","numbers","key","epub","ipa","apk","jar","odt","ods","pptm","docm","xlsm","usdz"]
        if ext == "zip" && office.contains(original) { return }
        let video = ext != "zip"
        item.category = video ? .video : .software
        item.detectedType = ext
        if item.engine != .video || !video {
            item.qualityLabel = ext.uppercased()
            item.format = ext.uppercased()
        }
        if item != items[index] { items[index] = item }
    }

    private var scanningFiles = false

    func rescan() {
        guard !scanningFiles else { return }
        let existing = items.filter { $0.status == .completed }
        guard !existing.isEmpty else { return }
        scanningFiles = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.scanningFiles = false }
            var changed = false
            for item in existing {
                let url = self.fileURL(for: item)
                guard url.lastPathComponent == item.localFileName else { continue }
                let signature = await Task.detached(priority: .utility) {
                    AvSignature.extensionForFile(url)
                }.value
                guard let signature,
                      let index = self.items.firstIndex(where: { $0.id == item.id }),
                      self.items[index] == item else { continue }
                self.applySignature(signature, at: index, url: url)
                if self.items[index] != item { changed = true }
            }
            if changed { self.save() }
        }
    }

    private func completed(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        classify(i)
        var result = items[i]
        let extractLater = result.extractWhenDone == true
        result.extractWhenDone = nil
        // Only replace the matching managed file after its new copy is complete.
        if let oldID = result.replacing, let old = items.first(where: { $0.id == oldID && $0.status == .completed }),
           old.localFileName == result.replaceName, result.totalBytes > 0,
           old.category == result.category,
           (old.localFileName as NSString).pathExtension.lowercased() == (result.localFileName as NSString).pathExtension.lowercased(),
           old.localFileName != result.localFileName,
           old.localFileName == (old.localFileName as NSString).lastPathComponent,
           items.filter({ $0.localFileName == old.localFileName }).count == 1 {
            let target = fileURL(for: old)
            if (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                do {
                    _ = try FileManager.default.replaceItemAt(target, withItemAt: fileURL(for: result))
                    result.localFileName = old.localFileName
                    result.title = old.localFileName
                    items.removeAll { $0.id == oldID }
                } catch { result.statusNote = "Could not replace original. Saved separately." }
            }
        }
        if let bookmark = result.folderBookmark {
            result.folderBookmark = nil
            let source = fileURL(for: result)
            Task { @MainActor in
                let success = await Task.detached(priority: .utility) {
                    do {
                        var stale = false
                        let url = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
                        guard !stale, url.startAccessingSecurityScopedResource() else { return false }
                        defer { url.stopAccessingSecurityScopedResource() }
                        let dest = AvFile.uniqueURL(in: url, filename: source.lastPathComponent)
                        try FileManager.default.copyItem(at: source, to: dest)
                        return true
                    } catch { return false }
                }.value
                if !success, let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].statusNote = "Folder copy failed. Your download is in Avenger. Tap Files to export."
                    save()
                }
            }
        }
        result.replacing = nil
        result.replaceName = nil
        if let idx = items.firstIndex(where: { $0.id == id }) { items[idx] = result }
        save()
        promptSaveItem = result
        if extractLater && result.detectedType == "zip" { extract(result) }
    }

    func extract(_ item: AvDownloadItem) {
        guard !extracting, item.detectedType == "zip" else { return }
        extracting = true
        extractionMessage = nil
        let archive = fileURL(for: item)
        let scratch = partDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let available = freeBytes
        Task { @MainActor in
            defer { self.extracting = false; try? FileManager.default.removeItem(at: scratch) }
            do {
                let files = try await Task.detached(priority: .userInitiated) {
                    try AvSignature.unpack(archive, into: scratch, available: available)
                }.value
                var count = 0
                for (temp, name) in files {
                    let output = self.dlDir.appendingPathComponent(self.reservedName(name))
                    try FileManager.default.moveItem(at: temp, to: output)
                    let size = Int64(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                    let ext = output.pathExtension.uppercased()
                    let file = AvDownloadItem(title: output.lastPathComponent, qualityLabel: ext, sourceURL: "", refererURL: "", format: ext, localFileName: output.lastPathComponent, category: AvFile.category(filename: output.lastPathComponent, mime: nil), engine: .localBlob, status: .completed, progress: 1, downloadedBytes: size, totalBytes: size, speedBytesPerSec: 0, statusNote: nil, errorMessage: nil, targetCompressHeight: nil)
                    self.items.insert(file, at: 0)
                    self.classify(0)
                    count += 1
                }
                self.save()
                self.extractionMessage = "Extracted \(count) file(s). The original ZIP is still available."
            } catch {
                self.extractionMessage = "Could not finish extraction. \(error.localizedDescription) Check storage and use an unencrypted, complete ZIP."
            }
        }
    }

    @Published var promptSaveItem: AvDownloadItem?
    @Published var isOnline = true

    private let mapLock = NSLock()
    private var videoTasks: [UUID: Task<Void, Never>] = [:]
    private var bgMap: [Int: UUID] = [:]
    private var bgTasks: [UUID: URLSessionDownloadTask] = [:]
    private var bgSpeed: [Int: (Date, Int64)] = [:]
    private var wkDLs: [ObjectIdentifier: (WKDownload, UUID, [NSKeyValueObservation], Timer)] = [:]
    private var wkStats: [ObjectIdentifier: (Date, Int64, Double)] = [:]
    private var wkExpected: [ObjectIdentifier: Int64] = [:]
    private var wkDest: [ObjectIdentifier: URL] = [:]


    static let shared = AvDownloadManager()
    static let backgroundID = "com.desktopbrowser.app.bgdl"
    private var reconciling = true
    private lazy var bgSession: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.backgroundID)
        c.isDiscretionary = false; c.sessionSendsLaunchEvents = true; c.timeoutIntervalForResource = 7200
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()
    private let key = "av_dl_v5"
    private let monitor = NWPathMonitor()
    private let mQueue = DispatchQueue(label: "av.net")
    private var primaryUA = AvScripts.desktopUA
    weak var focusedTab: AvTab?
    weak var activeWebView: WKWebView?
    // Retain only the originating private store while its transfer is resumable.
    private var privateStores: [UUID: WKWebsiteDataStore] = [:]
    private var privateResume: [UUID: Data] = [:]
    private var stopping = Set<UUID>()
    private var resumeAfterStop = Set<UUID>()
    private var discardAfterStop = Set<UUID>()
    private func stopped(_ id: UUID, resumeData: Data? = nil) {
        guard stopping.remove(id) != nil else { return }
        if discardAfterStop.remove(id) != nil { clean(id) }
        else if let resumeData { keepResume(resumeData, id: id) }
        if resumeAfterStop.remove(id) != nil { resume(id) }
        scheduleQueue()
    }
    private func isolatedData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }
    private func rememberOrigin(_ store: WKWebsiteDataStore, id: UUID) {
        if !store.isPersistent { privateStores[id] = store }
    }
    private func sourceStore(_ id: UUID) -> WKWebsiteDataStore {
        privateStores[id] ?? .default()
    }

    var dlDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("AvengerDownloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return d
    }
    private(set) lazy var partDir: URL = {
        let fm = FileManager.default
        let old = dlDir.appendingPathComponent("Partials", isDirectory: true)
        let target = AvRecords.directory.appendingPathComponent("Partials", isDirectory: true)
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: target.path) {
            do { try fm.moveItem(at: old, to: target) } catch { return old }
        }
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }()
    var videoPlaylist: [URL] {
        items.filter { $0.category == .video && $0.status == .completed }.map { fileURL(for: $0) }
    }
    var activeCount: Int { items.filter { [.downloading,.merging,.converting,.waitingForNetwork].contains($0.status) }.count }

    override init() {
        super.init(); AvRecords.removeStalePreviews(); _ = partDir; load(); rescan()
        reconnect()
        monitor.pathUpdateHandler = { [weak self] p in
            let on = (p.status == .satisfied)
            DispatchQueue.main.async {
                guard let s = self else { return }
                s.pathReady = true
                s.cellular = p.usesInterfaceType(.cellular)
                s.onWiFi = p.usesInterfaceType(.wifi)
                let wasOff = !s.isOnline; s.isOnline = on
            if !s.onWiFi {
                for item in s.items where item.managed && item.status == .downloading && (s.wifiOnly || item.wifiRequired == true) {
                        s.pause(item.id)
                        s.resume(item.id)
                    }
                }
                s.scheduleQueue()
                if on && (wasOff || s.items.contains(where: { $0.status == .waitingForNetwork })) {
                    s.items.filter { $0.status == .waitingForNetwork }.forEach { s.resume($0.id) }
                }
            }
        }
        monitor.start(queue: mQueue)
    }
    deinit { monitor.cancel() }

    func fileURL(for item: AvDownloadItem) -> URL { dlDir.appendingPathComponent(item.localFileName) }
    private func partURL(_ id: UUID) -> URL { partDir.appendingPathComponent("\(id.uuidString).part") }
    private func resumeURL(_ id: UUID) -> URL { partDir.appendingPathComponent("\(id.uuidString).rd") }
    private func hlsDir(_ id: UUID) -> URL {
        let d = partDir.appendingPathComponent("HLS_\(id.uuidString)", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return d
    }

    func registerCompletedImage(url: URL, title: String) {
        let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let ext = url.pathExtension.isEmpty ? "PNG" : url.pathExtension.uppercased()
        items.insert(AvDownloadItem(title: title, qualityLabel: "Screenshot", sourceURL: "", refererURL: "", format: ext, localFileName: url.lastPathComponent, category: .image, engine: .localBlob, status: .completed, progress: 1, downloadedBytes: sz, totalBytes: sz, speedBytesPerSec: 0, statusNote: nil, errorMessage: nil, targetCompressHeight: nil), at: 0)
    }

    // Generic file download (IDM Dynamic first, background URLSession fallback)
    func startGeneric(url: URL, referer: String, filename: String, mime: String?, expectedBytes: Int64, category: AvCategory, store: WKWebsiteDataStore, choice: AvChoice) {
        let dest = dlDir.appendingPathComponent(reservedName(filename))
        let ext = dest.pathExtension.isEmpty ? category.rawValue : dest.pathExtension.uppercased()
        var item = AvDownloadItem(title: dest.lastPathComponent, qualityLabel: ext, sourceURL: url.absoluteString, refererURL: referer, format: ext, localFileName: dest.lastPathComponent, category: category, engine: .background, status: .queued, progress: 0, downloadedBytes: 0, totalBytes: max(0, expectedBytes), speedBytesPerSec: 0, statusNote: nil, errorMessage: nil, targetCompressHeight: nil)
        choice.apply(&item)
        rememberOrigin(store, id: item.id)
        items.insert(item, at: 0)
        scheduleQueue()
    }

    private func launchGenericFast(_ item: AvDownloadItem) {
        let id = item.id
        guard videoTasks[id] == nil else { return }
        guard let u = URL(string: item.sourceURL) else { launchBG(item, resumeData: nil); return }
        let store = sourceStore(id)
        let dst = partDir.appendingPathComponent(UUID().uuidString + ".staged")
        videoTasks[id] = Task { [weak self] in
            guard let self = self else { return }
            defer { try? FileManager.default.removeItem(at: dst) }
            let req = await self.buildReq(u, ref: item.refererURL, prof: AvBypass.all(self.primaryUA)[0], store: store, isVideo: false, onlyWiFi: item.wifiRequired == true)
            let dyn = AvDynamicDownloader(
                request: req, destinationURL: dst, partDir: self.partDir, id: id, maxConnections: self.connectionBudget, validateMedia: false,
                onProgress: { [weak self] w, e, spd, workers in
                    DispatchQueue.main.async {
                        guard let s = self, let i = s.items.firstIndex(where: { $0.id == id }) else { return }
                        s.items[i].downloadedBytes = w; s.items[i].totalBytes = e; s.items[i].speedBytesPerSec = spd
                        if e > 0 { s.items[i].progress = min(0.98, Double(w) / Double(e)) }
                        s.items[i].statusNote = workers > 1 ? "IDM Turbo (\(workers) streams)" : nil
                    }
                },
                onMerging: { [weak self] in
                    DispatchQueue.main.async {
                        guard let s = self, let i = s.items.firstIndex(where: { $0.id == id }) else { return }
                        guard s.items[i].status == .downloading else { return }
                        s.items[i].status = .merging; s.items[i].progress = 0.99; s.items[i].statusNote = "Combining chunks..."
                    }
                }
            )
            do {
                if try await dyn.download() {
                    try await MainActor.run {
                        try Task.checkCancellation()
                        try self.publish(dst, item: item)
                        self.videoTasks[id] = nil
                    }
                } else {
                    await MainActor.run { self.videoTasks.removeValue(forKey: id); if !Task.isCancelled { self.launchBG(item, resumeData: nil) } }
                }
            } catch is CancellationError {
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == id }), self.items[i].status == .downloading { self.items[i].status = .paused; self.items[i].speedBytesPerSec = 0 }
                    self.videoTasks.removeValue(forKey: id)
                }
            } catch {
                await MainActor.run {
                    self.videoTasks.removeValue(forKey: id)
                    guard !Task.isCancelled else { return }
                    if let i = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[i].speedBytesPerSec = 0
                        self.items[i].status = avIsNetErr(error) ? .waitingForNetwork : .paused
                        self.items[i].statusNote = avIsNetErr(error) ? "Connection lost — auto-resumes" : "Paused — tap Resume"
                        self.items[i].errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    // Caller holds mapLock. A completion can precede getAllTasks on relaunch.
    private func restoreMapping(_ task: URLSessionDownloadTask) -> UUID? {
        if let id = bgMap[task.taskIdentifier] { return id }
        guard let description = task.taskDescription, let id = UUID(uuidString: description),
              bgTasks[id] == nil else { return nil }
        bgMap[task.taskIdentifier] = id
        bgTasks[id] = task
        return id
    }

    private func reconnect() {
        bgSession.getAllTasks { tasks in
            DispatchQueue.main.async {
                for case let task as URLSessionDownloadTask in tasks {
                    guard task.state == .running || task.state == .suspended else { continue }
                    guard let uuid = task.taskDescription, let id = UUID(uuidString: uuid),
                          let i = self.items.firstIndex(where: { $0.id == id }),
                          ![.completed, .cancelled].contains(self.items[i].status) else {
                        task.taskDescription = nil
                        task.cancel()
                        continue
                    }
                    self.mapLock.lock()
                    let mapped = self.restoreMapping(task)
                    self.mapLock.unlock()
                    guard mapped == id else { task.taskDescription = nil; task.cancel(); continue }
                    self.items[i].status = .downloading
                    self.items[i].statusNote = nil
                    if task.state == .suspended { task.resume() }
                }
                self.reconciling = false
                self.scheduleQueue()
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.save()
            AvRecords.flush()
            AvBackgroundEvents.finish()
        }
    }

    private func launchBG(_ item: AvDownloadItem, resumeData: Data?) {
        let id = item.id
        let store = sourceStore(id)
        if privateStores[id] != nil {
            // Never put a private URL, cookie header or resume payload into a background session.
            guard let url = URL(string: item.sourceURL) else { return }
            videoTasks[id] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.videoTasks[id] = nil; self.scheduleQueue() }
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                do {
            var request = await self.buildReq(url, ref: item.refererURL, prof: AvBypass.all(self.primaryUA)[0], store: store, isVideo: false)
            if item.wifiRequired == true { request.allowsCellularAccess = false }
                    try Task.checkCancellation()
                    let (file, response) = try await session.download(for: request)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        throw URLError(.badServerResponse)
                    }
                    try self.publish(file, item: item)
                } catch {
                    guard !Task.isCancelled, let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                    self.items[i].status = avIsNetErr(error) ? .waitingForNetwork : .failed
                    self.items[i].errorMessage = error.localizedDescription
                }
            }
            return
        }
        if let rd = resumeData {
            let t = bgSession.downloadTask(withResumeData: rd)
            t.taskDescription = id.uuidString
            mapLock.lock(); bgMap[t.taskIdentifier] = id; bgTasks[id] = t; mapLock.unlock(); t.resume(); return
        }
        guard let u = URL(string: item.sourceURL) else { return }
        videoTasks[id] = Task { @MainActor in
            defer { self.videoTasks[id] = nil }
            let req = await self.buildReq(u, ref: item.refererURL, prof: AvBypass.all(self.primaryUA)[0], store: store, isVideo: false, onlyWiFi: item.wifiRequired == true)
            await MainActor.run {
                guard !Task.isCancelled, self.items.contains(where: { $0.id == id && $0.status == .downloading }) else { return }
                let t = self.bgSession.downloadTask(with: req)
                t.taskDescription = id.uuidString
                self.mapLock.lock(); self.bgMap[t.taskIdentifier] = id; self.bgTasks[id] = t; self.mapLock.unlock(); t.resume()
            }
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bw: Int64, totalBytesWritten tw: Int64, totalBytesExpectedToWrite te: Int64) {
        mapLock.lock()
        guard let id = bgMap[downloadTask.taskIdentifier] else { mapLock.unlock(); return }
        let now = Date(); var spd = 0.0
        if let prev = bgSpeed[downloadTask.taskIdentifier] {
            let dt = now.timeIntervalSince(prev.0)
            if dt < 0.25 && tw < te { mapLock.unlock(); return }
            spd = Double(max(0, tw - prev.1)) / max(0.05, dt)
        }
        bgSpeed[downloadTask.taskIdentifier] = (now, tw)
        mapLock.unlock()
        DispatchQueue.main.async {
            guard let i = self.items.firstIndex(where: { $0.id == id }) else { return }
            self.items[i].downloadedBytes = tw; let exp = te > 0 ? te : self.items[i].totalBytes
            if exp > 0 { self.items[i].totalBytes = exp; self.items[i].progress = min(0.99, Double(tw) / Double(exp)) }
            self.items[i].speedBytesPerSec = spd; self.items[i].statusNote = nil
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo loc: URL) {
        mapLock.lock(); let id = restoreMapping(downloadTask); mapLock.unlock()
        guard let id = id else { return }
        let tmp = partDir.appendingPathComponent("fin_\(id.uuidString)_\(downloadTask.taskIdentifier).tmp"); try? FileManager.default.removeItem(at: tmp)
        do { try FileManager.default.moveItem(at: loc, to: tmp) } catch {
            self.urlSession(session, task: downloadTask, didCompleteWithError: error)
            return
        }
        let resp = downloadTask.response
        DispatchQueue.main.async {
            self.mapLock.lock()
            let current = self.bgMap.removeValue(forKey: downloadTask.taskIdentifier) == id
            self.bgSpeed.removeValue(forKey: downloadTask.taskIdentifier)
            if current { self.bgTasks.removeValue(forKey: id) }
            self.mapLock.unlock()
            guard current, self.items.contains(where: { $0.id == id && ![.cancelled, .completed].contains($0.status) }) else { try? FileManager.default.removeItem(at: tmp); return }
            try? FileManager.default.removeItem(at: self.resumeURL(id))
            guard let i = self.items.firstIndex(where: { $0.id == id }) else { try? FileManager.default.removeItem(at: tmp); return }
            if let response = resp as? HTTPURLResponse, !(200...299).contains(response.statusCode) {
                try? FileManager.default.removeItem(at: tmp)
                self.items[i].status = .failed
                self.items[i].errorMessage = "HTTP " + String(response.statusCode)
                return
            }
            let dest = self.dlDir.appendingPathComponent(self.reservedName(self.items[i].localFileName, excluding: id))
            do {
                try FileManager.default.moveItem(at: tmp, to: dest)
                let sz = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
                self.items[i].localFileName = dest.lastPathComponent; self.items[i].title = dest.lastPathComponent
                self.items[i].category = AvFile.category(filename: dest.lastPathComponent, mime: resp?.mimeType)
                self.items[i].status = .completed; self.items[i].progress = 1; self.items[i].speedBytesPerSec = 0; self.items[i].statusNote = nil
                if sz > 0 { self.items[i].downloadedBytes = sz; self.items[i].totalBytes = sz }
                self.completed(id)
            } catch { self.items[i].status = .failed; self.items[i].errorMessage = error.localizedDescription }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) {
        guard let err = err else { return }
        mapLock.lock()
        if let download = task as? URLSessionDownloadTask { _ = restoreMapping(download) }
        let id = bgMap.removeValue(forKey: task.taskIdentifier); bgSpeed.removeValue(forKey: task.taskIdentifier); if let id = id { bgTasks.removeValue(forKey: id) }; mapLock.unlock()
        guard let id = id else { return }
        if let rd = (err as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data { try? rd.write(to: resumeURL(id)) }
        DispatchQueue.main.async {
            guard let i = self.items.firstIndex(where: { $0.id == id }) else { return }
            if (err as NSError).code == NSURLErrorCancelled && self.items[i].status != .downloading { return }
            self.items[i].speedBytesPerSec = 0
            self.items[i].status = avIsNetErr(err) ? .waitingForNetwork : .paused
            self.items[i].statusNote = avIsNetErr(err) ? "Connection lost — auto-resumes" : "Interrupted — tap Resume"
            self.items[i].errorMessage = err.localizedDescription
        }
    }

    // Native WKDownloadDelegate with live byte-size & speed tracking + disk-size polling fallback
    func attachWKDownload(_ dl: WKDownload, referer: String, store: WKWebsiteDataStore, resumeItem: AvDownloadItem? = nil) {
        dl.delegate = self
        let objID = ObjectIdentifier(dl)
        var item = resumeItem ?? AvDownloadItem(title: "Starting download...", qualityLabel: "File", sourceURL: dl.originalRequest?.url?.absoluteString ?? "", refererURL: referer, format: "FILE", localFileName: "dl_\(Int(Date().timeIntervalSince1970))", category: .software, engine: .wkDownload, status: .downloading, progress: 0, downloadedBytes: 0, totalBytes: 0, speedBytesPerSec: 0, statusNote: nil, errorMessage: nil, targetCompressHeight: nil)
        item.status = .downloading
        rememberOrigin(store, id: item.id)
        items.insert(item, at: 0)
        wkStats[objID] = (Date(), 0, 0)
        let o1 = dl.progress.observe(\.completedUnitCount, options: [.new]) { [weak self, weak dl] _, _ in
            if let dl = dl { DispatchQueue.main.async { self?.updateWKProgress(id: item.id, download: dl) } }
        }
        let o2 = dl.progress.observe(\.fractionCompleted, options: [.new]) { [weak self, weak dl] _, _ in
            if let dl = dl { DispatchQueue.main.async { self?.updateWKProgress(id: item.id, download: dl) } }
        }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self, weak dl] _ in
            if let dl = dl { DispatchQueue.main.async { self?.updateWKProgress(id: item.id, download: dl) } }
        }
        wkDLs[objID] = (dl, item.id, [o1, o2], timer)
    }

    private func updateWKProgress(id: UUID, download: WKDownload) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].status == .downloading else { return }
        let objID = ObjectIdentifier(download), prog = download.progress
        var expected = wkExpected[objID] ?? items[i].totalBytes
        if expected <= 0 && prog.totalUnitCount > 1024 { expected = prog.totalUnitCount; wkExpected[objID] = expected }
        var completed: Int64 = 0
        if prog.totalUnitCount > 1024 || prog.completedUnitCount > 1024 {
            completed = max(0, prog.completedUnitCount)
        } else if let dst = wkDest[objID] {
            let fm = FileManager.default
            if let sz = (try? fm.attributesOfItem(atPath: dst.path)[.size] as? Int64), sz > 0 { completed = sz }
            else if let sz = (try? fm.attributesOfItem(atPath: dst.path + ".download")[.size] as? Int64), sz > 0 { completed = sz }
        }
        if completed == 0 && expected > 1024 && prog.fractionCompleted > 0 {
            completed = Int64(Double(expected) * min(0.99, prog.fractionCompleted))
        }
        let now = Date(); var speed = items[i].speedBytesPerSec
        if let prev = wkStats[objID] {
            let dt = now.timeIntervalSince(prev.0)
            if dt >= 0.35 && completed > prev.1 {
                let raw = Double(completed - prev.1) / dt
                speed = prev.2 > 0 ? (prev.2 * 0.4 + raw * 0.6) : raw
                wkStats[objID] = (now, completed, speed)
            } else if let tp = prog.throughput, tp > 0 && speed <= 0 {
                speed = Double(tp); wkStats[objID] = (prev.0, prev.1, speed)
            } else if dt > 4.0 && completed == prev.1 {
                speed = 0; wkStats[objID] = (now, completed, 0)
            }
        } else { wkStats[objID] = (now, completed, 0) }
        if completed > 0 { items[i].downloadedBytes = completed }
        if expected > 0 { items[i].totalBytes = expected }
        items[i].progress = (expected > 0 && completed > 0) ? min(0.99, Double(completed) / Double(expected)) : min(0.99, max(0, prog.fractionCompleted))
        items[i].speedBytesPerSec = speed
        items[i].statusNote = nil
    }

    private func cleanupWK(_ objID: ObjectIdentifier) -> UUID? {
        wkStats.removeValue(forKey: objID)
        wkExpected.removeValue(forKey: objID)
        wkDest.removeValue(forKey: objID)
        guard let e = wkDLs.removeValue(forKey: objID) else { return nil }
        e.2.forEach { $0.invalidate() }
        e.3.invalidate()
        return e.1
    }

    func download(_ dl: WKDownload, decideDestinationUsing resp: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let objID = ObjectIdentifier(dl)
        let proposed = AvFile.resolveFilename(response: resp, url: resp.url, fallback: suggestedFilename)
        let expLen = resp.expectedContentLength
        DispatchQueue.main.async {
            let accept: (AvChoice?) -> Void = { [weak self] choice in
                guard let self, let choice else { completionHandler(nil); return }
                if let (_, ref, store) = self.awaitingWK.removeValue(forKey: objID) {
                    self.attachWKDownload(dl, referer: ref, store: store)
                }
                guard let record = self.wkDLs[objID] else { completionHandler(nil); return }
                let dest = self.dlDir.appendingPathComponent(self.reservedName(choice.name, excluding: record.1))
                let cat = AvFile.category(filename: dest.lastPathComponent, mime: resp.mimeType)
                self.wkDest[objID] = dest
                if expLen > 0 { self.wkExpected[objID] = expLen }
                if let e = self.wkDLs[objID], let i = self.items.firstIndex(where: { $0.id == e.1 }) {
                    choice.apply(&self.items[i])
                    let ext = dest.pathExtension.isEmpty ? "FILE" : dest.pathExtension.uppercased()
                    self.items[i].title = dest.lastPathComponent
                    self.items[i].localFileName = dest.lastPathComponent
                    self.items[i].category = cat
                    self.items[i].format = ext
                    self.items[i].qualityLabel = ext
                    self.items[i].statusNote = nil
                    if expLen > 0 { self.items[i].totalBytes = expLen }
                }
                completionHandler(dest)
            }
            if let (_, ref, store) = self.awaitingWK[objID], let url = resp.url ?? dl.originalRequest?.url {
                let answer = AvDestinationAnswer { [weak self] choice in
                    if choice == nil { self?.awaitingWK[objID] = nil }
                    accept(choice)
                }
                self.ask(AvPendingDownload(url: url, referer: ref, filename: proposed, mimeType: resp.mimeType,
                    expectedBytes: max(0, expLen), category: AvFile.category(filename: proposed, mime: resp.mimeType), store: store, answer: answer))
            } else if let record = self.wkDLs[objID], let item = self.items.first(where: { $0.id == record.1 }) {
                accept(AvChoice(name: item.replaceName ?? item.localFileName, replace: item.replacing, extract: item.extractWhenDone == true))
            } else {
                self.awaitingWK[objID] = nil
                completionHandler(nil)
            }
        }
    }

    func downloadDidFinish(_ dl: WKDownload) {
        DispatchQueue.main.async {
            guard let id = self.cleanupWK(ObjectIdentifier(dl)), let i = self.items.firstIndex(where: { $0.id == id }) else { return }
            let sz = (try? FileManager.default.attributesOfItem(atPath: self.fileURL(for: self.items[i]).path)[.size] as? Int64) ?? 0
            if self.privateStores[id] != nil {
                self.items[i].sourceURL = ""
                self.items[i].refererURL = ""
                self.privateStores[id] = nil
                self.privateResume[id] = nil
            }
            self.items[i].status = .completed; self.items[i].progress = 1; self.items[i].speedBytesPerSec = 0; self.items[i].statusNote = nil
            if sz > 0 { self.items[i].downloadedBytes = sz; self.items[i].totalBytes = sz }
            try? FileManager.default.removeItem(at: self.resumeURL(id)); self.completed(id)
        }
    }

    func download(_ dl: WKDownload, didFailWithError err: Error, resumeData: Data?) {
        DispatchQueue.main.async {
            self.awaitingWK[ObjectIdentifier(dl)] = nil
            guard let id = self.cleanupWK(ObjectIdentifier(dl)) else { return }
            if let rd = resumeData { self.keepResume(rd, id: id) }
            guard let i = self.items.firstIndex(where: { $0.id == id }) else { return }
            self.items[i].speedBytesPerSec = 0; self.items[i].status = avIsNetErr(err) ? .waitingForNetwork : .paused
            self.items[i].statusNote = avIsNetErr(err) ? "Connection lost — auto-resumes" : "Interrupted — tap Resume"
            self.items[i].errorMessage = err.localizedDescription
        }
    }



    func saveRemoteImageToPhotos(url: URL, referer: String, store: WKWebsiteDataStore, name: String, done: @escaping (Bool, String) -> Void) {
        Task {
            let req = await buildReq(url, ref: referer, prof: AvBypass.all(primaryUA)[0], store: store, isVideo: false)
            guard let (data, _) = try? await isolatedData(req), !data.isEmpty else {
                await MainActor.run { done(false, "Image download failed") }; return
            }
            let filename = name
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + AvFile.sanitize(filename))
            do { try data.write(to: tmp, options: .withoutOverwriting) }
            catch { await MainActor.run { done(false, "Could not save image") }; return }
            AvPhotoSaver.save(fileURL: tmp, fallback: UIImage(data: data)) { ok, msg in try? FileManager.default.removeItem(at: tmp); done(ok, msg) }
        }
    }

    // Video Resolution & Ad Filtering
    private func hlsDur(_ txt: String) -> Double {
        txt.components(separatedBy: .newlines).reduce(0.0) { acc, line in
            guard line.hasPrefix("#EXTINF:"), let c = line.dropFirst(8).firstIndex(of: ","), let v = Double(line.dropFirst(8)[..<c].trimmingCharacters(in: .whitespaces)) else { return acc }
            return acc + v
        }
    }
    func resolveOptions(from detected: [AvDetectedVideo], activeSrc: String, activeDur: Double, activeH: Int, webView: WKWebView) async -> (main: [AvDetectedVideo], others: [AvDetectedVideo]) {
        var res: [AvDetectedVideo] = [], seen = Set<String>()
        let store = await MainActor.run { webView.configuration.websiteDataStore }
        primaryUA = await MainActor.run { webView.customUserAgent ?? AvScripts.desktopUA }
        for item in detected {
            var e = item; e.sourceGroup = item.url
            if !activeSrc.isEmpty && (item.url == activeSrc || activeSrc.contains(item.url) || item.url.contains(activeSrc)) {
                e.isActiveMatch = true; if e.durationSeconds <= 0 && activeDur > 0 { e.durationSeconds = activeDur }
            }
            if item.format == "HLS", let u = URL(string: item.url) {
                let vars = await parseHLS(u, base: e, store: store)
                if !vars.isEmpty { vars.forEach { if seen.insert($0.url).inserted { res.append($0) } }; continue }
            }
            if seen.insert(e.url).inserted { res.append(e) }
        }
        if res.contains(where: { $0.durationSeconds >= 25 }) || activeDur >= 25 {
            for i in res.indices where res[i].durationSeconds > 0 && res[i].durationSeconds < 25 && !res[i].isActiveMatch { res[i].isLikelyAd = true }
        }
        let nonAds = res.filter { !$0.isLikelyAd }.sorted { a, b in
            if a.isActiveMatch != b.isActiveMatch { return a.isActiveMatch }
            if (a.durationSeconds >= 25) != (b.durationSeconds >= 25) { return a.durationSeconds >= 25 }
            if abs(a.durationSeconds - b.durationSeconds) > 15 { return a.durationSeconds > b.durationSeconds }
            if a.sortScore != b.sortScore { return a.sortScore > b.sortScore }
            if (a.estimatedBytes ?? 0) != (b.estimatedBytes ?? 0) { return (a.estimatedBytes ?? 0) > (b.estimatedBytes ?? 0) }
            return a.detectedAt > b.detectedAt
        }
        let ads = res.filter { $0.isLikelyAd }
        guard let w = nonAds.first else { return ([], ads) }
        var main = nonAds.filter { $0.sourceGroup == w.sourceGroup || (w.isActiveMatch && $0.isActiveMatch) || (w.durationSeconds > 0 && $0.durationSeconds > 0 && abs($0.durationSeconds - w.durationSeconds) <= 2 && $0.format == w.format) }
        let other = nonAds.filter { !main.contains($0) } + ads
        main.sort { $0.sortScore > $1.sortScore }
        let origH = max(avSnapRes(activeH), avSnapRes((main[0].sortScore <= 2160 && main[0].sortScore != 780 && main[0].sortScore != 650) ? main[0].sortScore : 0))
        main[0].qualityLabel = origH > 0 ? "\(origH)p - Original" : "\(main[0].qualityLabel) - Original"
        if origH > 0 { main[0].sortScore = origH }; main[0].isOriginal = true
        let exH = Set(main.map { avSnapRes($0.sortScore) }.filter { $0 > 0 })
        if let mp4 = main.first(where: { $0.format == "MP4" }) {
            let cap = origH > 0 ? origH : 1080
            for th in [1080,720,480,360,240] where th < cap && !exH.contains(th) {
                var c = mp4; c.qualityLabel = "\(th)p"; c.sortScore = th; c.isOriginal = false; c.targetCompressHeight = th
                if let est = mp4.estimatedBytes, est > 0, cap > 0 { c.estimatedBytes = max(100_000, Int64(Double(est) * pow(Double(th)/Double(cap), 1.65))) }
                main.append(c)
            }
        }
        main.sort { $0.isOriginal != $1.isOriginal ? $0.isOriginal : $0.sortScore > $1.sortScore }
        return (main, other)
    }
    private func parseHLS(_ master: URL, base: AvDetectedVideo, store: WKWebsiteDataStore) async -> [AvDetectedVideo] {
        guard let (d, _) = try? await fetchBypass(master, ref: base.referer, store: store), let txt = String(data: d, encoding: .utf8), txt.contains("#EXTM3U") else { return [] }
        if !txt.contains("#EXT-X-STREAM-INF") {
            var s = base; let du = hlsDur(txt); if du > 0 { s.durationSeconds = du }; s.sourceGroup = master.absoluteString; return [s]
        }
        var out: [AvDetectedVideo] = [], pend: String?
        for line in txt.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            if line.hasPrefix("#EXT-X-STREAM-INF:") { pend = line }
            else if let info = pend, !line.isEmpty, !line.hasPrefix("#"), let u = URL(string: line, relativeTo: master)?.absoluteURL {
                var lbl = "HLS", sc = 780
                if let r = info.range(of: "RESOLUTION="), let h = (info[r.upperBound...].split(separator: ",").first.map(String.init) ?? "").lowercased().split(separator: "x").dropFirst().first.flatMap({ Int($0) }) {
                    let s = avSnapRes(h); let lh = s > 0 ? s : h; lbl = "\(lh)p"; sc = lh
                } else if let r = info.range(of: "BANDWIDTH="), let bw = Int(info[r.upperBound...].split(separator: ",").first.map(String.init) ?? "") { lbl = "\(bw/1000) kbps"; sc = bw/10000 }
                out.append(.init(title: base.title, url: u.absoluteString, qualityLabel: lbl, format: "HLS", referer: base.referer, sortScore: sc, estimatedBytes: nil, durationSeconds: base.durationSeconds, isLikelyAd: base.isLikelyAd, isActiveMatch: base.isActiveMatch, sourceGroup: master.absoluteString, detectedAt: base.detectedAt))
                pend = nil
            }
        }
        if !out.isEmpty, out[0].durationSeconds <= 0, let vu = URL(string: out[0].url), let (vd, _) = try? await fetchBypass(vu, ref: base.referer, store: store), let vt = String(data: vd, encoding: .utf8) {
            let du = hlsDur(vt); if du > 0 { for i in out.indices { out[i].durationSeconds = du } }
        }
        return out
    }

    // Unified Controls
    func startVideo(_ opt: AvDetectedVideo, webView: WKWebView, choice: AvChoice) {
        primaryUA = webView.customUserAgent ?? AvScripts.desktopUA
        let name = choice.name
        var item = AvDownloadItem(title: name, qualityLabel: opt.targetCompressHeight != nil ? "\(opt.qualityLabel) (Compressed)" : opt.qualityLabel, sourceURL: opt.url, refererURL: opt.referer, format: opt.format, localFileName: reservedName(name), category: .video, engine: .video, status: .queued, progress: 0, downloadedBytes: 0, totalBytes: opt.estimatedBytes ?? 0, speedBytesPerSec: 0, statusNote: "Connecting...", errorMessage: nil, targetCompressHeight: opt.targetCompressHeight)
        choice.apply(&item)
        rememberOrigin(webView.configuration.websiteDataStore, id: item.id)
        items.insert(item, at: 0); scheduleQueue()
    }

    private func keepResume(_ data: Data, id: UUID) {
        guard items.contains(where: { $0.id == id && $0.status != .cancelled }) else { return }
        if privateStores[id] != nil { privateResume[id] = data }
        else { try? data.write(to: resumeURL(id), options: .atomic) }
    }

    private func stopActiveTasks(for id: UUID, saveResume: Bool) {
        resumeAfterStop.remove(id)
        if !saveResume { discardAfterStop.insert(id) }
        guard stopping.insert(id).inserted else { return }
        if let task = videoTasks[id] {
            task.cancel()
            Task { @MainActor [weak self] in
                await task.value
                self?.stopped(id)
            }
            return
        }
        mapLock.lock()
        let bgTask = bgTasks.removeValue(forKey: id)
        if let bgTask {
            bgTask.taskDescription = nil
            bgMap.removeValue(forKey: bgTask.taskIdentifier)
            bgSpeed.removeValue(forKey: bgTask.taskIdentifier)
        }
        mapLock.unlock()
        if let bgTask {
            bgTask.cancel { [weak self] data in
                DispatchQueue.main.async { self?.stopped(id, resumeData: data) }
            }
        } else if let kv = wkDLs.first(where: { $0.value.1 == id }) {
            _ = cleanupWK(kv.key)
            kv.value.0.cancel { [weak self] data in
                DispatchQueue.main.async { self?.stopped(id, resumeData: data) }
            }
        } else {
            stopped(id)
        }
    }

    func pause(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if [.queued, .downloading, .merging, .converting, .waitingForNetwork].contains(items[i].status) {
            items[i].status = .paused; items[i].speedBytesPerSec = 0; items[i].statusNote = "Paused — tap Resume"
        }
        stopActiveTasks(for: id, saveResume: true)
    }

    func resume(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }),
              [.paused, .waitingForNetwork, .cancelled, .failed].contains(items[i].status) else { return }
        if stopping.contains(id) { resumeAfterStop.insert(id); return }
        if items[i].managed {
            items[i].speedBytesPerSec = 0
            items[i].statusNote = nil
            items[i].status = .queued
            scheduleQueue()
        } else if items[i].engine == .wkDownload { launch(id) }
    }

    private func launch(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items[i]
        items[i].status = .downloading; items[i].errorMessage = nil; items[i].statusNote = item.downloadedBytes > 0 ? "Resuming..." : "Connecting..."
        if item.engine == .video {
            guard videoTasks[id] == nil else { return }
            AvNetworkScope.$restrictCellular.withValue(item.wifiRequired == true) { launchVideo(id) }
        } else if item.engine == .background {
            if AvDynamicDownloader.hasLedger(in: partDir, id: id) { launchGenericFast(item) }
            else if privateStores[id] == nil, !wifiOnly, item.wifiRequired != true, let rd = try? Data(contentsOf: resumeURL(id)) { launchBG(item, resumeData: rd) }
            else { launchGenericFast(item) }
        } else if item.engine == .wkDownload {
            let store = sourceStore(id)
            let data = store.isPersistent ? (try? Data(contentsOf: resumeURL(id))) : privateResume[id]
            if let rd = data {
                guard let wv = activeWebView, wv.configuration.websiteDataStore === store else {
                    items[i].status = .paused
                    items[i].statusNote = "Resume from the original browsing session."
                    return
                }
                wv.resumeDownload(fromResumeData: rd) { [weak self] dl in
                    DispatchQueue.main.async {
                        guard let self, self.items.contains(where: { $0.id == id && $0.status == .downloading }) else {
                            dl.cancel { _ in }
                            return
                        }
                        self.items.removeAll { $0.id == id }
                        self.privateStores[id] = nil
                        self.privateResume[id] = nil
                        self.attachWKDownload(dl, referer: item.refererURL, store: store, resumeItem: item)
                    }
                }
            } else {
                launchGenericFast(item)
            }
        }
    }

    func cancel(_ id: UUID) {
        stopActiveTasks(for: id, saveResume: false)
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].status = .cancelled; items[i].speedBytesPerSec = 0; items[i].statusNote = nil
        }
    }

    func delete(_ item: AvDownloadItem) {
        stopActiveTasks(for: item.id, saveResume: false)
        if let current = items.first(where: { $0.id == item.id }), current.status == .completed,
           !items.contains(where: { $0.id != current.id && $0.localFileName.caseInsensitiveCompare(current.localFileName) == .orderedSame }) {
            let file = fileURL(for: current).standardizedFileURL
            var directory: ObjCBool = false
            if file.deletingLastPathComponent().path == dlDir.standardizedFileURL.path,
               FileManager.default.fileExists(atPath: file.path, isDirectory: &directory), !directory.boolValue {
                try? FileManager.default.removeItem(at: file)
            }
        }
        items.removeAll { $0.id == item.id }
        privateStores[item.id] = nil
        privateResume[item.id] = nil
    }

    private func clean(_ id: UUID) {
        privateResume[id] = nil
        AvDynamicDownloader.removeWorkspace(in: partDir, id: id)
        try? FileManager.default.removeItem(at: partURL(id))
        try? FileManager.default.removeItem(at: partURL(id).appendingPathExtension("etag"))
        try? FileManager.default.removeItem(at: resumeURL(id))
        try? FileManager.default.removeItem(at: partDir.appendingPathComponent("HLS_\(id.uuidString)", isDirectory: true))
    }

    private func launchVideo(_ id: UUID) {
        let store = sourceStore(id)
        guard let snap = items.first(where: { $0.id == id }), let u = URL(string: snap.sourceURL) else { return }
        videoTasks[id] = Task { [weak self] in
            guard let self = self else { return }
            // Conversion and format detection may rename files. Keep all intermediate
            // names in a fresh, per-attempt workspace until publication succeeds.
            let stage = self.partDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let dst = stage.appendingPathComponent("video").appendingPathExtension((snap.localFileName as NSString).pathExtension)
            do {
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: stage) }
                if snap.format == "HLS" || snap.sourceURL.lowercased().contains(".m3u8") { try await self.dlHLS(u, ref: snap.refererURL, dst: dst, id: id, store: store) }
                else { try await self.dlDirect(u, ref: snap.refererURL, dst: dst, id: id, store: store) }
                try Task.checkCancellation()
                let valid = try self.finalizeVideo(dst)
                let finalURL = await self.compressIfNeeded(valid, targetH: snap.targetCompressHeight, id: id)
                try await MainActor.run {
                    try Task.checkCancellation()
                    try self.publish(finalURL, item: snap)
                    self.videoTasks[id] = nil
                }
            } catch is CancellationError {
                await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }), self.items[i].status == .downloading { self.items[i].status = .paused; self.items[i].speedBytesPerSec = 0 }; self.videoTasks.removeValue(forKey: id) }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled else { self.videoTasks.removeValue(forKey: id); return }
                    if let i = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[i].speedBytesPerSec = 0
                        if avIsNetErr(error) { self.items[i].status = .waitingForNetwork; self.items[i].statusNote = "Connection lost — auto-resumes" }
                        else if let e = error as? AvDLError, e.isBlock { self.items[i].status = .paused; self.items[i].statusNote = "Server blocked or expired" }
                        else { self.items[i].status = .failed; self.items[i].statusNote = nil }
                        self.items[i].errorMessage = error.localizedDescription
                    }
                    self.videoTasks.removeValue(forKey: id)
                }
            }
        }
    }
    private func compressIfNeeded(_ input: URL, targetH: Int?, id: UUID) async -> URL {
        guard let h = targetH, !AvFile.needsVLC(input), AvMediaValidator.inspectFile(input) != .mpegTS, input.pathExtension.lowercased() != "ts" else { return input }
        let preset = h >= 1080 ? AVAssetExportPreset1920x1080 : h >= 720 ? AVAssetExportPreset1280x720 : h >= 480 ? AVAssetExportPreset640x480 : h >= 360 ? AVAssetExportPresetMediumQuality : AVAssetExportPresetLowQuality
        return await convertVideo(input, preset: preset, height: h, id: id)
    }

    @MainActor
    private func convertVideo(_ input: URL, preset: String, height h: Int, id: UUID) async -> URL {
        guard !Task.isCancelled, let i = items.firstIndex(where: { $0.id == id }),
              let exporter = AvVideoExport(input: input, preset: preset) else { return input }
        let out = input.deletingLastPathComponent().appendingPathComponent("\(input.deletingPathExtension().lastPathComponent)_c\(h)p.mp4")
        items[i].status = .converting
        items[i].progress = 0
        items[i].speedBytesPerSec = 0
        items[i].statusNote = "Compressing to \(h)p..."
        let ok = await exporter.run(to: out) { [weak self] p in
            guard let self, let index = self.items.firstIndex(where: { $0.id == id }),
                  self.items[index].status == .converting else { return }
            self.items[index].progress = min(0.99, p)
            self.items[index].statusNote = "Compressing to \(h)p (\(Int(p*100))%)..."
        }
        return ok && FileManager.default.fileExists(atPath: out.path) ? out : input
    }
    private func finalizeVideo(_ url: URL) throws -> URL {
        let sz = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        if sz < 4096 { try? FileManager.default.removeItem(at: url); throw AvDLError.bad("Empty/blocked video. Tap Refresh.") }
        if url.pathExtension.lowercased() == "mkv" { return url }
        switch AvMediaValidator.inspectFile(url) {
        case .invalidHTML: try? FileManager.default.removeItem(at: url); throw AvDLError.bad("Server sent HTML instead of video.")
        case .mpegTS:
            if url.pathExtension.lowercased() != "ts" { let t = url.deletingPathExtension().appendingPathExtension("ts"); try FileManager.default.moveItem(at: url, to: t); return t }
            return url
        case .webm:
            if url.pathExtension.lowercased() != "webm" && url.pathExtension.lowercased() != "mkv" {
                let w = url.deletingPathExtension().appendingPathExtension(AvSignature.extensionForFile(url) ?? "webm"); try FileManager.default.moveItem(at: url, to: w); return w
            }
            return url
        default: return url
        }
    }

    private func dlDirect(_ u: URL, ref: String, dst: URL, id: UUID, store: WKWebsiteDataStore) async throws {
        let p = partURL(id)
        let existingSingle = (try? FileManager.default.attributesOfItem(atPath: p.path)[.size] as? Int64) ?? 0
        let hasDyn = AvDynamicDownloader.hasLedger(in: partDir, id: id)

        if (existingSingle == 0 || hasDyn), let firstProf = AvBypass.all(primaryUA).first {
            try Task.checkCancellation()
            let dynReq = await buildReq(u, ref: ref, prof: firstProf, store: store)
            let dyn = AvDynamicDownloader(
                request: dynReq, destinationURL: dst, partDir: partDir, id: id, maxConnections: self.connectionBudget, validateMedia: true,
                onProgress: { [weak self] w, e, spd, workers in
                    DispatchQueue.main.async {
                        guard let s = self, let i = s.items.firstIndex(where: { $0.id == id }) else { return }
                        s.items[i].downloadedBytes = w; s.items[i].totalBytes = e; s.items[i].speedBytesPerSec = spd
                        if e > 0 { s.items[i].progress = min(0.98, Double(w) / Double(e)) }
                        s.items[i].statusNote = workers > 1 ? "IDM Turbo (\(workers) streams)" : nil
                    }
                },
                onMerging: { [weak self] in
                    DispatchQueue.main.async {
                        guard let s = self, let i = s.items.firstIndex(where: { $0.id == id }) else { return }
                        guard s.items[i].status == .downloading else { return }
                        s.items[i].status = .merging; s.items[i].progress = 0.99; s.items[i].statusNote = "Combining chunks..."
                    }
                }
            )
            do {
                if try await dyn.download() { return }
            } catch is CancellationError {
                throw CancellationError()
            } catch AvDynamicError.rangeNotSupported {
                // Fall back to single stream below
            } catch AvDynamicError.httpStatus(let code) {
                if hasDyn { throw AvDLError.http(code) }
            } catch AvDynamicError.invalidMedia(let msg) {
                throw AvDLError.bad(msg)
            } catch {
                if hasDyn { throw error }
            }
        }

        var lastErr: Error = AvDLError.http(410)
        for (idx, prof) in AvBypass.all(primaryUA).enumerated() {
            try Task.checkCancellation(); if idx > 0 { await note(id, "Bypass: \(prof.name)...") }
            var r = 0
            while r < 3 {
                try Task.checkCancellation(); let req = await buildReq(u, ref: ref, prof: prof, store: store)
                do {
                    try await AvStreamWriter().stream(req, to: p) { [weak self] w, e, spd in
                        DispatchQueue.main.async {
                            guard let s = self, let i = s.items.firstIndex(where: { $0.id == id }) else { return }
                            s.items[i].downloadedBytes = w; s.items[i].speedBytesPerSec = spd
                            if e > 0 { s.items[i].totalBytes = e; s.items[i].progress = min(0.98, Double(w)/Double(e)) }
                            s.items[i].statusNote = idx == 0 ? nil : "Bypass: \(prof.name)"
                        }
                    }
                    try Task.checkCancellation(); try FileManager.default.moveItem(at: p, to: dst); try? FileManager.default.removeItem(at: p.appendingPathExtension("etag")); return
                } catch is CancellationError { throw CancellationError() }
                catch {
                    lastErr = error
                    if avIsNetErr(error) { r += 1; if r < 3 { await note(id, "Retrying (\(r)/3)..."); try await Task.sleep(nanoseconds: UInt64(r * 2) * 1_000_000_000); continue }; throw error }
                    if case AvDLError.bad(_) = error { try? FileManager.default.removeItem(at: p) }; break
                }
            }
        }
        throw lastErr
    }

    private func dlHLS(_ u: URL, ref: String, dst: URL, id: UUID, store: WKWebsiteDataStore) async throws {
        let (d, _) = try await fetchBypass(u, ref: ref, store: store)
        guard var txt = String(data: d, encoding: .utf8), txt.contains("#EXTM3U") else { throw AvDLError.bad("Invalid HLS playlist.") }
        var base = u
        if txt.contains("#EXT-X-STREAM-INF") {
            let f = AvDetectedVideo(title: "Video", url: u.absoluteString, qualityLabel: "HLS", format: "HLS", referer: ref, sortScore: 780, estimatedBytes: nil)
            if let b = (await parseHLS(u, base: f, store: store)).sorted(by: { $0.sortScore > $1.sortScore }).first, let bu = URL(string: b.url) {
                base = bu; let (vd, _) = try await fetchBypass(bu, ref: ref, store: store); if let vt = String(data: vd, encoding: .utf8) { txt = vt }
            }
        }
        if txt.contains("#EXT-X-KEY") && !txt.contains("METHOD=NONE") { throw AvDLError.encrypted }
        var segs: [URL] = []
        for l in txt.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            if l.hasPrefix("#EXT-X-MAP:"), let r = l.range(of: "URI=\""), let end = l[r.upperBound...].firstIndex(of: "\""), let su = URL(string: String(l[r.upperBound..<end]), relativeTo: base)?.absoluteURL { segs.append(su) }
            else if !l.isEmpty && !l.hasPrefix("#"), let su = URL(string: l, relativeTo: base)?.absoluteURL { segs.append(su) }
        }
        guard !segs.isEmpty else { throw AvDLError.noSegs }
        let dir = hlsDir(id), total = segs.count; var done = 0, existing: Int64 = 0, pending: [Int] = []
        for i in 0..<total {
            if let sz = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("s_\(i).ts").path)[.size] as? Int64), sz > 0 { done += 1; existing += sz } else { pending.append(i) }
        }
        let start = Date(); var sess: Int64 = 0
        let cfg = URLSessionConfiguration.ephemeral; cfg.httpMaximumConnectionsPerHost = 6; cfg.timeoutIntervalForRequest = 20
        let s = URLSession(configuration: cfg); defer { s.finishTasksAndInvalidate() }
        let profs = AvBypass.all(primaryUA); var nxt = 0
        try await withThrowingTaskGroup(of: Int64.self) { g in
            func add(_ idx: Int) {
                let su = segs[idx], f = dir.appendingPathComponent("s_\(idx).ts")
                g.addTask { try Task.checkCancellation(); let raw = try await self.fetchSeg(su, ref: ref, profs: profs, s: s, store: store); let cl = AvMediaValidator.cleanSeg(raw); try cl.write(to: f); return Int64(cl.count) }
            }
            while nxt < min(connectionBudget, pending.count) { add(pending[nxt]); nxt += 1 }
            for try await b in g {
                done += 1; sess += b; let tot = existing + sess, prog = min(0.98, Double(done)/Double(total)), spd = Double(sess)/max(0.25, Date().timeIntervalSince(start))
                await MainActor.run {
                    if let i = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[i].progress = prog; self.items[i].downloadedBytes = tot; self.items[i].totalBytes = Int64(Double(tot)/max(0.01, prog))
                        self.items[i].speedBytesPerSec = spd; self.items[i].statusNote = "Segment \(done)/\(total)"
                    }
                }
                if nxt < pending.count { add(pending[nxt]); nxt += 1 }
            }
        }
        await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }), !Task.isCancelled { self.items[i].status = .merging; self.items[i].progress = 0.99; self.items[i].statusNote = "Combining..." } }
        try Task.checkCancellation()
        try Data().write(to: dst, options: .withoutOverwriting)
        let w = try FileHandle(forWritingTo: dst); defer { try? w.close() }
        for i in 0..<total {
            let r = try FileHandle(forReadingFrom: dir.appendingPathComponent("s_\(i).ts")); defer { try? r.close() }
            while let c = try r.read(upToCount: 1_048_576), !c.isEmpty { try Task.checkCancellation(); try w.write(contentsOf: c) }
        }
        try? FileManager.default.removeItem(at: dir)
    }
    private func fetchSeg(_ u: URL, ref: String, profs: [AvBypass], s: URLSession, store: WKWebsiteDataStore) async throws -> Data {
        var last: Error = AvDLError.http(410)
        for p in profs {
            for att in 0..<2 {
                try Task.checkCancellation(); let req = await buildReq(u, ref: ref, prof: p, store: store)
                do {
                    let (d, r) = try await s.data(for: req)
                    if let h = r as? HTTPURLResponse {
                        if (200...299).contains(h.statusCode) { if AvMediaValidator.isBadMime(h.value(forHTTPHeaderField: "Content-Type")) || AvMediaValidator.inspect(d) == .invalidHTML { last = AvDLError.bad("HTML segment"); break }; return d }
                        last = AvDLError.http(h.statusCode); if [403,410,429,503].contains(h.statusCode) { break }
                    } else { return d }
                } catch is CancellationError { throw CancellationError() }
                catch { last = error; if avIsNetErr(error) && att == 0 { try await Task.sleep(nanoseconds: 1_500_000_000); continue }; throw error }
            }
        }
        throw last
    }
    private func fetchBypass(_ u: URL, ref: String, store: WKWebsiteDataStore) async throws -> (Data, AvBypass) {
        var last: Error = AvDLError.http(410)
        for p in AvBypass.all(primaryUA) {
            try Task.checkCancellation(); let req = await buildReq(u, ref: ref, prof: p, store: store)
            do {
                let (d, r) = try await isolatedData(req)
                if let h = r as? HTTPURLResponse {
                    if (200...299).contains(h.statusCode) { if AvMediaValidator.inspect(d) == .invalidHTML { last = AvDLError.bad("HTML"); continue }; return (d, p) }
                    last = AvDLError.http(h.statusCode)
                } else { return (d, p) }
            } catch { last = error; if avIsNetErr(error) { throw error } }
        }
        throw last
    }
    private func buildReq(_ u: URL, ref: String, prof: AvBypass, store: WKWebsiteDataStore, isVideo: Bool = true, onlyWiFi: Bool = false) async -> URLRequest {
        var r = URLRequest(url: u)
        r.httpShouldHandleCookies = false
        r.allowsCellularAccess = !onlyWiFi && !AvNetworkScope.restrictCellular && !UserDefaults.standard.bool(forKey: "transfer.wifi")
        r.setValue(prof.ua, forHTTPHeaderField: "User-Agent"); r.setValue("*/*", forHTTPHeaderField: "Accept"); r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        switch prof.ref {
        case .full: if !ref.isEmpty { r.setValue(ref, forHTTPHeaderField: "Referer") }
        case .root: if let ru = URL(string: ref), let sc = ru.scheme, let h = ru.host { r.setValue("\(sc)://\(h)/", forHTTPHeaderField: "Referer") }
        case .none: break
        }
        if prof.origin, let ru = URL(string: ref), let sc = ru.scheme, let h = ru.host { r.setValue("\(sc)://\(h)", forHTTPHeaderField: "Origin") }
        if prof.secFetch && isVideo { r.setValue("video", forHTTPHeaderField: "Sec-Fetch-Dest"); r.setValue("no-cors", forHTTPHeaderField: "Sec-Fetch-Mode") }
        if prof.cookies {
            let all: [HTTPCookie] = await withCheckedContinuation { c in DispatchQueue.main.async { store.httpCookieStore.getAllCookies { c.resume(returning: $0) } } }
            // Let Foundation apply domain, path, expiry and secure-cookie rules.
            let jar = URLSessionConfiguration.ephemeral.httpCookieStorage
            all.forEach { jar?.setCookie($0) }
            if let cookies = jar?.cookies(for: u), !cookies.isEmpty {
                for (key, value) in HTTPCookie.requestHeaderFields(with: cookies) {
                    r.setValue(value, forHTTPHeaderField: key)
                }
            }
        }
        return r
    }
    private func note(_ id: UUID, _ s: String) async { await MainActor.run { if let i = self.items.firstIndex(where: { $0.id == id }) { self.items[i].statusNote = s } } }
    private func load() {
        guard let d = AvRecords.read(key), let v = try? JSONDecoder().decode([AvDownloadItem].self, from: d) else { return }
        items = v.map { var c = $0; if [.downloading,.merging,.converting].contains(c.status) { c.status = .paused; c.speedBytesPerSec = 0; c.statusNote = "Paused — tap Resume" }; return c }
    }
    private func save() {
        lastSave = Date()
        let records: [AvDownloadItem] = items.compactMap { item in
            guard privateStores[item.id] != nil else { return item }
            guard item.status == .completed else { return nil }
            var copy = item
            copy.sourceURL = ""
            copy.refererURL = ""
            return copy
        }
        if let d = try? JSONEncoder().encode(records) { AvRecords.write(d, key) }
    }
}

// MARK: - Tab & Browser Store

private final class AvWeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: AvTab?
    init(_ t: AvTab) { target = t }
    func userContentController(_ ucc: WKUserContentController, didReceive msg: WKScriptMessage) { target?.handleMessage(msg) }
}

final class AvTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate {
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
    private var previewGeneration = 0

    func discardPreview() {
        previewGeneration &+= 1
        if snapshot != nil { snapshot = nil }
    }
    @Published var isScrolledCompact = false
    @Published var detectedVideos: [AvDetectedVideo] = []
    @Published var activeVideoHeight = 0
    @Published var activeVideoSrc = ""
    @Published var activeVideoDuration = 0.0
    @Published var isInWebFullscreen = false

    private(set) var resident: WKWebView?
    private var resumeOffset: CGFloat?
    private var resumeURL: URL?
    private var safeMethod = true
    var lastUsed = Date()
    var sessionChanged: (() -> Void)?
    var webView: WKWebView {
        if let resident { return resident }
        return createWebView()
    }

    private var privateData: WKWebsiteDataStore?
    var pinned = false
    var group = ""
    var page: AvSession.Page {
        let y = resumeOffset ?? resident?.scrollView.contentOffset.y ?? 0
        var entry = AvSession.Page(address: urlString, title: String(title.prefix(256)),
                                   offset: y.isFinite ? Double(max(0, y)) : 0)
        entry.pinned = pinned
        entry.group = group
        guard !isStartPage, safeMethod, entry.url != nil else {
            return .init(address: "", title: "", offset: 0, pinned: pinned, group: group)
        }
        return entry
    }

    func restore(_ entry: AvSession.Page) {
        guard !isPrivate, let url = entry.url else { return }
        isStartPage = false
        urlString = url.absoluteString
        displayHost = Self.cleanHost(url)
        title = entry.title.isEmpty ? displayHost : entry.title
        resumeURL = url
        resumeOffset = CGFloat(entry.offset)
    }

    func activate() {
        lastUsed = Date()
        guard resident == nil, let url = resumeURL else { return }
        configureSite(url.host?.lowercased() ?? ""); userHost = url.host?.lowercased()
        webView.load(URLRequest(url: url))
    }

    func suspendIfIdle(stillInactive: @escaping () -> Bool) {
        guard let view = resident, !view.canGoBack, !view.canGoForward, !view.isLoading, !isInWebFullscreen,
              let url = page.url, view.url == url else { return }
        let stamp = lastUsed
        let document = pageID
        view.requestMediaPlaybackState { [weak self, weak view] state in
            guard state == .none, let view else { return }
            let check = "window.avEdited === false && !document.querySelector('iframe,frame,textarea,[contenteditable],input:not([type=hidden]),audio,video')"
            view.evaluateJavaScript(check, in: nil, in: .defaultClient) { result in
                guard case .success(let value) = result, value as? Bool == true,
                      let self, self.resident === view, self.lastUsed == stamp, self.pageID == document,
                      stillInactive(), !view.canGoBack, !view.canGoForward, !view.isLoading, view.url == url,
                      !self.isInWebFullscreen, self.page.url == url else { return }
                self.resumeOffset = view.scrollView.contentOffset.y
                self.resumeURL = url
                self.obs.removeAll()
                view.navigationDelegate = nil
                view.uiDelegate = nil
                view.scrollView.delegate = nil
                view.removeFromSuperview()
                self.resident = nil
                self.canGoBack = false
                self.canGoForward = false
                self.detectedVideos.removeAll()
            }
        }
    }
    weak var dl: AvDownloadManager?
    var onHistory: ((String, String) -> Void)?
    var onOpenPicker: (() -> Void)?
    var onBlockedAd: (() -> Void)?
    var onTracker: (() -> Void)?
    var deniedLocations: (() -> [String])?
    func reloadIfResident() { resident?.reload() }
    var onPopup: ((URLRequest, Bool) -> Void)?
    var siteConfig: ((String) -> (Bool, Bool))?
    var permissionRule: ((String) -> AvSiteRule)?
    private var locationHost = ""
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let rules = [permissionRule?(origin.host.lowercased()), permissionRule?(hostKey)]
        for rule in rules {
            if (type != .microphone && rule?.camera == false) || (type != .camera && rule?.microphone == false) {
                decisionHandler(.deny); return
            }
        }
        decisionHandler(.prompt)
    }
    var opener: UUID?
    var pageID = UUID()
    var hostKey: String { (resident?.url ?? URL(string: urlString))?.host?.lowercased() ?? "" }

    func configureSite(_ host: String) {
        let restricted = permissionRule?(host).location == false ? host : ""
        if restricted != locationHost { locationHost = restricted; configureScripts() }
        guard let (ads, mobile) = siteConfig?(host),
              ads != isAdBlock || mobile != isMobile else { return }
        isAdBlock = ads
        isMobile = mobile
        configureScripts()
    }

    func openPopup(_ request: URLRequest) {
        guard let url = request.url else { return }
        configureSite(url.host?.lowercased() ?? "")
        userHost = url.host?.lowercased()
        isStartPage = false
        urlString = url.absoluteString
        displayHost = Self.cleanHost(url)
        title = displayHost
        webView.load(request)
        sessionChanged?()
    }
    var onConfirmDL: ((AvPendingDownload) -> Void)?
    var onToast: ((String) -> Void)?
    var isDark: Bool
    var isMobile: Bool
    var isAdBlock: Bool

    var downloadPDFs: Bool
    private var obs: [NSKeyValueObservation] = []
    private var lastY: CGFloat = 0
    private var scrollDistance: CGFloat = 0
    private var userHost: String?
    private var lastImg: (url: URL, at: Date)?

    init(isPrivate: Bool, dark: Bool, mobile: Bool, adBlock: Bool, downloadPDFs: Bool, dl: AvDownloadManager) {
        self.isPrivate = isPrivate; self.isDark = dark; self.isMobile = mobile; self.isAdBlock = adBlock; self.downloadPDFs = downloadPDFs; self.dl = dl
        super.init()
    }

    private func createWebView() -> WKWebView {
        let mobile = isMobile
        let cfg = WKWebViewConfiguration()
        cfg.preferences.isFraudulentWebsiteWarningEnabled = !UserDefaults.standard.bool(forKey: "av.noFraudWarnings")
        cfg.allowsInlineMediaPlayback = true; cfg.allowsPictureInPictureMediaPlayback = true; cfg.allowsAirPlayForMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []; cfg.preferences.isElementFullscreenEnabled = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        cfg.defaultWebpagePreferences.preferredContentMode = mobile ? .mobile : .desktop; cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        if isPrivate {
            let data = privateData ?? WKWebsiteDataStore.nonPersistent()
            privateData = data
            cfg.websiteDataStore = data
        }
        let webView = WKWebView(frame: .zero, configuration: cfg)
        webView.isFindInteractionEnabled = true
        resident = webView
        if dl?.focusedTab === self { dl?.activeWebView = webView }
        webView.configuration.userContentController.add(AvWeakHandler(self), name: "avengerVideo")
        if !isPrivate {
            webView.configuration.userContentController.add(AvWeakHandler(self), contentWorld: .defaultClient, name: "avSignInNotice")
        }
        configureScripts()
        webView.navigationDelegate = self; webView.uiDelegate = self; webView.scrollView.delegate = self
        webView.allowsBackForwardNavigationGestures = true; webView.isOpaque = false; webView.backgroundColor = .systemBackground
        webView.customUserAgent = nil
        obs = [
            webView.observe(\.canGoBack, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoForward = w.canGoForward } },
            webView.observe(\.isLoading, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.isLoading = w.isLoading } },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { self?.estimatedProgress = w.estimatedProgress } },
            webView.observe(\.fullscreenState, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { withAnimation(.easeInOut(duration: 0.2)) { self?.isInWebFullscreen = (w.fullscreenState == .enteringFullscreen || w.fullscreenState == .inFullscreen) } } },
            webView.observe(\.title, options: [.new]) { [weak self] w, _ in DispatchQueue.main.async { guard let s = self, !s.isStartPage else { return }; let t = (w.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines); s.title = t.isEmpty ? s.displayHost : t } },
            webView.observe(\.url, options: [.new]) { [weak self] w, _ in
                DispatchQueue.main.async {
                    guard let s = self, let u = w.url, !s.isStartPage else { return }
                    if s.urlString != u.absoluteString { s.snapshot = nil; s.detectedVideos.removeAll(); s.activeVideoHeight = 0; s.activeVideoSrc = ""; s.activeVideoDuration = 0 }
                    s.urlString = u.absoluteString; s.displayHost = Self.cleanHost(u); s.sessionChanged?()
                }
            }
        ]
        return webView
    }
    deinit { resident?.configuration.userContentController.removeScriptMessageHandler(forName: "avengerVideo") }

    func configureScripts() {
        guard let webView = resident else { return }
        let ucc = webView.configuration.userContentController; ucc.removeAllUserScripts(); ucc.removeAllContentRuleLists()
        let blocked = deniedLocations?() ?? []
        if !isPrivate {
            let loginNotice = """
            document.addEventListener('submit', function(e) {
                if (!e.isTrusted || !window.isSecureContext || location.protocol !== 'https:' || window.top !== window) return;
                const form = e.target;
                if (form instanceof HTMLFormElement && form.querySelector('input[type=password]') &&
                    new URL(form.action, location.href).origin === location.origin)
                    window.webkit.messageHandlers.avSignInNotice.postMessage(true);
            },true);
            """
            ucc.addUserScript(WKUserScript(source: loginNotice, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        }
        if let data = try? JSONEncoder().encode(blocked), let hosts = String(data: data, encoding: .utf8) {
            let script = "if(" + (locationHost.isEmpty ? "false" : "true") + " || " + hosts + ".includes(location.hostname.toLowerCase())){try{Object.defineProperty(navigator,'geolocation',{value:undefined,configurable:false})}catch{}}"
            ucc.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = false; webView.configuration.preferences.isElementFullscreenEnabled = true
        let edits = "window.avEdited = false; document.addEventListener('input', () => { window.avEdited = true }, true)"
        ucc.addUserScript(WKUserScript(source: edits, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        ucc.addUserScript(WKUserScript(source: AvScripts.universalDLJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: AvScripts.popUpJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if isAdBlock {
            ucc.addUserScript(WKUserScript(source: AvScripts.adBlockJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            AvAdBlockerEngine.shared.prepare { [weak self] l in guard let s = self, s.isAdBlock, let l = l else { return }; s.resident?.configuration.userContentController.add(l) }
        }
        ucc.addUserScript(WKUserScript(source: AvScripts.fullscreenJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: AvScripts.snifferJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: AvScripts.videoOverlayJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    }


    func enterFullscreen() { webView.evaluateJavaScript("if(window.__avengerEnterVideoFullscreen)window.__avengerEnterVideoFullscreen();", completionHandler: nil) }
    func refreshVideos() { detectedVideos.removeAll(); activeVideoHeight = 0; activeVideoSrc = ""; activeVideoDuration = 0; webView.evaluateJavaScript("if(window.__avengerResetAndRescan)window.__avengerResetAndRescan();", completionHandler: nil) }

    var loginNotice: ((String) -> Void)?
    func handleMessage(_ msg: WKScriptMessage) {
        if msg.name == "avSignInNotice" {
            if !isPrivate, msg.frameInfo.isMainFrame, msg.webView === resident,
               msg.frameInfo.securityOrigin.protocol == "https", msg.frameInfo.securityOrigin.host.lowercased() == hostKey,
               resident?.hasOnlySecureContent == true, resident?.url?.port == nil, !hostKey.isEmpty,
               UserDefaults.standard.bool(forKey: "vault.ask") { loginNotice?(hostKey) }
            return
        }
        guard let b = msg.body as? [String: Any], let t = b["type"] as? String else { return }
        switch t {
        case "stream":
            guard let u = b["url"] as? String, !u.isEmpty else { return }
            let q = (b["quality"] as? String) ?? "Direct Video", f = (b["format"] as? String) ?? "MP4"
            let dur = (b["duration"] as? NSNumber)?.doubleValue ?? 0, sz = (b["size"] as? NSNumber)?.int64Value ?? 0, ad = (b["isAd"] as? Bool) ?? false
            let det = AvDetectedVideo(title: (b["title"] as? String) ?? title, url: u, qualityLabel: q, format: f, referer: (b["referer"] as? String) ?? urlString, sortScore: Self.qScore(q, f), estimatedBytes: sz > 0 ? sz : nil, durationSeconds: dur, isLikelyAd: ad, sourceGroup: u)
            DispatchQueue.main.async {
                if let i = self.detectedVideos.firstIndex(where: { $0.url == u }) {
                    if dur > 0 { self.detectedVideos[i].durationSeconds = dur; self.detectedVideos[i].isLikelyAd = ad }
                    if sz > 0 && (self.detectedVideos[i].estimatedBytes ?? 0) == 0 { self.detectedVideos[i].estimatedBytes = sz }
                } else { self.detectedVideos.append(det) }
            }
        case "openPicker":
            let vh = (b["videoHeight"] as? NSNumber)?.intValue ?? 0, src = (b["activeSrc"] as? String) ?? "", dur = (b["activeDuration"] as? NSNumber)?.doubleValue ?? 0
            DispatchQueue.main.async { self.activeVideoHeight = vh; self.activeVideoSrc = src; self.activeVideoDuration = dur; self.onOpenPicker?() }
        case "clearStreams": DispatchQueue.main.async { self.detectedVideos.removeAll() }
        case "blockedAd": DispatchQueue.main.async { self.onBlockedAd?() }
        case "touchedImage":
            if let s = b["url"] as? String, !s.isEmpty, let u = URL(string: s) { lastImg = (u, Date()) } else { lastImg = nil }
        case "downloadIntent":
            if let s = b["url"] as? String, let u = URL(string: s), ["http","https"].contains(u.scheme?.lowercased() ?? "") {
                let name = AvFile.resolveFilename(response: nil, url: u)
                DispatchQueue.main.async { self.onConfirmDL?(AvPendingDownload(url: u, referer: self.urlString, filename: name, mimeType: nil, expectedBytes: 0, category: AvFile.category(filename: name, mime: nil), store: self.webView.configuration.websiteDataStore)) }
            }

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
        URLRequest(url: u)
    }
    func loadInput(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        let u: URL? = (t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://")) ? URL(string: t)
            : (!t.contains(" ") && (t.contains(".") || t.lowercased().hasPrefix("localhost"))) ? URL(string: "https://\(t)")
            : AvSearchProvider.current.url(t)
        guard var target = u, target.host?.isEmpty == false else { onToast?("Invalid address"); return }
        if target.scheme?.lowercased() == "http", var parts = URLComponents(url: target, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            guard let secure = parts.url else { return }
            target = secure
        }
        if target.password != nil { onToast?("Remove the password from the address"); return }
        if UserDefaults.standard.bool(forKey: "av.cleanLinks"), var parts = URLComponents(url: target, resolvingAgainstBaseURL: false), let query = parts.percentEncodedQuery {
            let pairs = query.components(separatedBy: "&")
            let keys = pairs.map { String($0.prefix { $0 != "=" }).lowercased() }
            if !keys.contains(where: { $0.contains("signature") || ["sig","token","policy"].contains($0) }) {
                let kept = zip(pairs, keys).filter { !$0.1.hasPrefix("utm_") && !["fbclid","gclid","msclkid"].contains($0.1) }.map { $0.0 }
                parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
                target = parts.url ?? target
            }
        }
        configureSite(target.host?.lowercased() ?? ""); resumeURL = nil; resumeOffset = nil; safeMethod = true; snapshot = nil
        userHost = target.host?.lowercased(); isStartPage = false; isScrolledCompact = false; detectedVideos.removeAll(); activeVideoHeight = 0; activeVideoSrc = ""; activeVideoDuration = 0
        urlString = target.absoluteString; displayHost = Self.cleanHost(target); title = displayHost; webView.load(buildReq(target)); sessionChanged?()
    }
    func goHome() { pageID = UUID(); resumeURL = nil; resumeOffset = nil; resident?.stopLoading(); isStartPage = true; isScrolledCompact = false; isInWebFullscreen = false; detectedVideos.removeAll(); title = "Start Page"; urlString = ""; displayHost = ""; sessionChanged?() }
    func goBackOrHome() { if webView.canGoBack { webView.goBack() } else { goHome() } }
    func applyDark(_ on: Bool) { isDark = on; if !isStartPage { resident?.evaluateJavaScript(on ? AvScripts.darkOnJS : AvScripts.darkOffJS, completionHandler: nil) } }
    func applyMobile(_ on: Bool) {
        isMobile = on; guard let webView = resident else { return }; webView.configuration.defaultWebpagePreferences.preferredContentMode = on ? .mobile : .desktop; webView.customUserAgent = nil; configureScripts()
        if !isStartPage { detectedVideos.removeAll(); if let u = webView.url { webView.load(buildReq(u)) } else { webView.reload() } }
    }
    func captureTabSnapshot(completion: (() -> Void)? = nil) {
        guard !isStartPage, let webView = resident, webView.bounds.width > 10, webView.bounds.height > 10 else {
            completion?()
            return
        }
        var finished = false
        let finish: () -> Void = {
            guard !finished else { return }
            finished = true
            completion?()
        }
        // Fallback so zoom animation never stalls if WebKit delays snapshot
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { finish() }
        previewGeneration &+= 1
        let generation = previewGeneration
        let document = pageID
        let address = webView.url
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(min(220, webView.bounds.width)))
        webView.takeSnapshot(with: config) { [weak self, weak webView] img, _ in
            DispatchQueue.main.async {
                if let self, let img, let webView, self.resident === webView,
                   self.previewGeneration == generation, self.pageID == document,
                   webView.url == address, !self.isStartPage {
                    self.snapshot = img
                }
                finish()
            }
        }
    }

    func captureFullPageScreenshot(completion: @escaping (AvScreenshotResult?) -> Void) {
        guard !isStartPage, let manager = dl else { completion(nil); return }
        webView.evaluateJavaScript("if(window.__avSetOverlaysVisible)window.__avSetOverlaysVisible(false);", completionHandler: nil)
        let pageTitle = title.isEmpty ? "Webpage" : title
        let privateCapture = isPrivate
        let capturedView = webView
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            capturedView.createPDF(configuration: WKPDFConfiguration()) { result in
                let finishImage: (UIImage?) -> Void = { img in
                    DispatchQueue.main.async {
                        capturedView.evaluateJavaScript("if(window.__avSetOverlaysVisible)window.__avSetOverlaysVisible(true);", completionHandler: nil)
                        guard let image = img else { completion(nil); return }
                        let jpeg = image.size.height > 4500
                        let ext = jpeg ? "jpg" : "png"
                        let name = "\(AvFile.sanitize(String(pageTitle.prefix(36))))_full_\(Int(Date().timeIntervalSince1970)).\(ext)"
                        let fileURL = privateCapture
                            ? AvRecords.previews.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
                            : manager.dlDir.appendingPathComponent(manager.reservedName(name))
                        DispatchQueue.global(qos: .userInitiated).async {
                            do {
                                guard let bytes = jpeg ? image.jpegData(compressionQuality: 0.9) : image.pngData() else {
                                    DispatchQueue.main.async { completion(nil) }
                                    return
                                }
                                try bytes.write(to: fileURL, options: [.withoutOverwriting, .completeFileProtection])
                            } catch {
                                DispatchQueue.main.async { completion(nil) }
                                return
                            }
                            DispatchQueue.main.async {
                                if privateCapture {
                                    completion(AvScreenshotResult(image: image, fileURL: fileURL, pageTitle: pageTitle,
                                        savedToPhotos: false, statusText: "Private preview", temporary: true))
                                } else {
                                    manager.registerCompletedImage(url: fileURL, title: "\(pageTitle) (Screenshot)")
                                    AvPhotoSaver.save(fileURL: fileURL, fallback: image) { ok, msg in
                                        completion(AvScreenshotResult(image: image, fileURL: fileURL, pageTitle: pageTitle,
                                            savedToPhotos: ok, statusText: msg))
                                    }
                                }
                            }
                        }
                    }
                }
                DispatchQueue.global(qos: .userInitiated).async {
                if case .success(let pdfData) = result,
                   let provider = CGDataProvider(data: pdfData as CFData),
                   let doc = CGPDFDocument(provider), let page = doc.page(at: 1) {
                    let rect = page.getBoxRect(.mediaBox)
                    if rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 {
                        let scale = min(2.0, 1200.0 / rect.width, 10000.0 / rect.height, sqrt(8_000_000 / rect.width / rect.height))
                        let size = CGSize(width: max(1, floor(rect.width * scale)), height: max(1, floor(rect.height * scale)))
                        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1.0
                        let rendered = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                            ctx.cgContext.translateBy(x: 0, y: size.height); ctx.cgContext.scaleBy(x: scale, y: -scale)
                            ctx.cgContext.translateBy(x: -rect.origin.x, y: -rect.origin.y); ctx.cgContext.drawPDFPage(page)
                        }
                        finishImage(rendered); return
                    }
                }
                DispatchQueue.main.async {
                    capturedView.takeSnapshot(with: WKSnapshotConfiguration()) { img, _ in finishImage(img) }
                }
                }
            }
        }
    }

    func downloadCurrentPageFile() {
        guard let u = URL(string: urlString) else { return }
        let name = AvFile.resolveFilename(response: nil, url: u, fallback: title)
        onConfirmDL?(AvPendingDownload(url: u, referer: urlString, filename: name, mimeType: nil, expectedBytes: 0, category: AvFile.category(filename: name, mime: nil), store: webView.configuration.websiteDataStore))
    }

    // Navigation & Download Delegates
    func webView(_ wv: WKWebView, decidePolicyFor nav: WKNavigationAction, preferences: WKWebpagePreferences, decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = isMobile ? .mobile : .desktop; preferences.allowsContentJavaScript = true
        if nav.targetFrame?.isMainFrame != false, nav.request.url?.scheme?.lowercased() == "http", UserDefaults.standard.bool(forKey: "av.strict") {
            decisionHandler(.cancel, preferences)
            onToast?("HTTP navigation blocked")
            return
        }
        if nav.shouldPerformDownload { decisionHandler(.download, preferences); return }
        if let u = nav.request.url {
            if nav.targetFrame?.isMainFrame == true { safeMethod = nav.request.httpMethod == "GET" }
            if AvAdBlockerEngine.isCaptchaURL(u) || u.scheme == "about" { decisionHandler(.allow, preferences); return }
            let main = nav.targetFrame?.isMainFrame ?? false, h = (u.host ?? "").lowercased()
            if nav.targetFrame == nil { decisionHandler(.allow, preferences); return }
            if !main && isAdBlock && AvAdBlockerEngine.isAdURL(u) {
                if ["google-analytics.com","googletagmanager.com","doubleclick.net","criteo.com"].contains(where: { h == $0 || h.hasSuffix("." + $0) }) { onTracker?() }
                onBlockedAd?()
                decisionHandler(.cancel, preferences)
                return
            }
            if main {
                if h != hostKey && h != userHost && AvAdBlockerEngine.isAdURL(u)
                    && !AvFile.isDownloadableURL(u) && nav.navigationType != .backForward {
                    decisionHandler(.cancel, preferences)
                    onPopup?(nav.request, nav.navigationType == .linkActivated)
                    return
                }
                if nav.navigationType == .linkActivated, nav.request.httpMethod == "GET",
                   UserDefaults.standard.bool(forKey: "av.cleanLinks"),
                   var parts = URLComponents(url: u, resolvingAgainstBaseURL: false), let query = parts.percentEncodedQuery,
                   !["signature","sig=","token","policy=","auth="].contains(where: { query.lowercased().contains($0) }) {
                    let kept = query.components(separatedBy: "&").filter { pair in
                        let key = String(pair.prefix { $0 != "=" }).lowercased()
                        return !key.hasPrefix("utm_") && !["fbclid","gclid","msclkid"].contains(key)
                    }
                    parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
                    if let cleanURL = parts.url, cleanURL != u {
                        var request = nav.request
                        request.url = cleanURL
                        decisionHandler(.cancel, preferences)
                        wv.load(request)
                        return
                    }
                }
                configureSite(h)
                preferences.preferredContentMode = isMobile ? .mobile : .desktop
            }
        }
        decisionHandler(.allow, preferences)
    }
    func webView(_ wv: WKWebView, decidePolicyFor resp: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let cd = (resp.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        let attach = cd.contains("attachment")
        let pdfDL = downloadPDFs && AvFile.isPDF(response: resp.response, url: resp.response.url)
        if attach || !resp.canShowMIMEType || pdfDL { decisionHandler(.download); return }
        decisionHandler(.allow)
    }
    func webView(_ wv: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        guard let manager = dl else { download.cancel { _ in }; return }
        manager.reviewWK(download, referer: urlString, store: wv.configuration.websiteDataStore)
    }
    func webView(_ wv: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard let manager = dl else { download.cancel { _ in }; return }
        manager.reviewWK(download, referer: urlString, store: wv.configuration.websiteDataStore)
    }
    func webView(_ wv: WKWebView, didCommit navigation: WKNavigation!) {
        pageID = UUID()
        userHost = nil
    }
    func webView(_ wv: WKWebView, didFinish nav: WKNavigation!) {
        let restoring = resumeURL != nil && resumeURL == wv.url
        if restoring, let y = resumeOffset {
            let scroll = wv.scrollView
            let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            scroll.setContentOffset(CGPoint(x: 0, y: min(y, bottom)), animated: false)
        }
        resumeURL = nil
        resumeOffset = nil
        sessionChanged?()
        if let u = wv.url, !AvAdBlockerEngine.isCaptchaURL(u), isDark {
            wv.evaluateJavaScript(AvScripts.darkOnJS, completionHandler: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.captureTabSnapshot() }
        guard !restoring, !isPrivate, !isStartPage, let u = wv.url?.absoluteString else { return }
        onHistory?((wv.title ?? "").isEmpty ? displayHost : (wv.title ?? displayHost), u)
    }
    func webView(_ wv: WKWebView, createWebViewWith cfg: WKWebViewConfiguration, for nav: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = nav.request.url, AvFile.isDownloadableURL(u), !AvAdBlockerEngine.isAdURL(u) {
            let name = AvFile.resolveFilename(response: nil, url: u)
            DispatchQueue.main.async { self.onConfirmDL?(AvPendingDownload(url: u, referer: self.urlString, filename: name, mimeType: nil, expectedBytes: 0, category: AvFile.category(filename: name, mime: nil), store: wv.configuration.websiteDataStore)) }
            return nil
        }
        if nav.targetFrame == nil {
            onPopup?(nav.request, nav.navigationType == .linkActivated && nav.sourceFrame.isMainFrame)
        }
        return nil
    }
    func webView(_ wv: WKWebView, contextMenuConfigurationForElement info: WKContextMenuElementInfo, completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        var actions: [UIAction] = []
        if let img = lastImg, Date().timeIntervalSince(img.at) < 3.5 {
            let imgURL = img.url, ref = urlString
            actions.append(UIAction(title: "Save Image to Photos", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
                guard let self else { return }
                let store = wv.configuration.websiteDataStore
                let name = imgURL.lastPathComponent.isEmpty ? "photo.jpg" : AvFile.sanitize(imgURL.lastPathComponent)
                let answer = AvDestinationAnswer { [weak self] choice in
                    guard let choice else { return }
                    self?.dl?.saveRemoteImageToPhotos(url: imgURL, referer: ref, store: store, name: choice.name) { [weak self] _, msg in self?.onToast?(msg) }
                }
                self.onConfirmDL?(AvPendingDownload(url: imgURL, referer: ref, filename: name, mimeType: nil, expectedBytes: 0, category: .image, store: store, answer: answer, photos: true))
            })
            actions.append(UIAction(title: "Download Image to Files", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
                let name = imgURL.lastPathComponent.isEmpty ? "image.jpg" : AvFile.sanitize(imgURL.lastPathComponent)
                self?.onConfirmDL?(AvPendingDownload(url: imgURL, referer: ref, filename: name, mimeType: "image/jpeg", expectedBytes: 0, category: .image, store: wv.configuration.websiteDataStore))
            })
            actions.append(UIAction(title: "Copy Image URL", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                UIPasteboard.general.string = imgURL.absoluteString; self?.onToast?("Image URL copied")
            })
        }
        if let link = info.linkURL {
            let ref = urlString
            actions.append(UIAction(title: "Download Link", image: UIImage(systemName: "arrow.down.doc")) { [weak self] _ in
                let name = AvFile.resolveFilename(response: nil, url: link)
                self?.onConfirmDL?(AvPendingDownload(url: link, referer: ref, filename: name, mimeType: nil, expectedBytes: 0, category: AvFile.category(filename: name, mime: nil), store: wv.configuration.websiteDataStore))
            })
        }
        if actions.isEmpty { completionHandler(nil); return }
        completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in UIMenu(title: "", children: actions) })
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { sessionChanged?() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { sessionChanged?() }
    func scrollViewDidScroll(_ sv: UIScrollView) {
        guard !isStartPage, !isInWebFullscreen else { return }
        let y = sv.contentOffset.y
        let delta = y - lastY
        lastY = y
        guard sv.isDragging || sv.isDecelerating else { scrollDistance = 0; return }
        if delta * scrollDistance < 0 { scrollDistance = 0 }
        scrollDistance += delta
        let collapse = y > 60 && scrollDistance > 28
        let expand = y <= 10 || scrollDistance < -18
        guard (collapse && !isScrolledCompact) || (expand && isScrolledCompact) else { return }
        scrollDistance = 0
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { isScrolledCompact = collapse }
    }
}

// Decode before publishing the store so a late read cannot overwrite edits.
struct AvLaunchRecords {
    var invalidLists = Set<String>()
    var session: AvSession?
    var favorites: [AvFavorite]?
    var history: [AvHistoryEntry]?
    var reading: [AvReadingItem]?

    init() {
        favorites = storedList([AvFavorite].self, "av_fav_v2")
        history = storedList([AvHistoryEntry].self, "av_hist_v2")
        reading = storedList([AvReadingItem].self, "av_read_v2")
        if UserDefaults.standard.object(forKey: "av_restore_tabs") as? Bool ?? true {
            session = AvSession.read()
        }
    }

    private mutating func storedList<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = AvRecords.read(name) else { return nil }
        do { return try JSONDecoder().decode(type, from: data) }
        catch {
            invalidLists.insert(name)
            NSLog("Avenger could not decode a browser list")
            return nil
        }
    }

}

final class AvBrowserStore: ObservableObject {
    @Published var restoreSession = UserDefaults.standard.object(forKey: "av_restore_tabs") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(restoreSession, forKey: "av_restore_tabs")
            if restoreSession { saveSession() } else { AvSession.clear() }
        }
    }
    @Published var suspendTabs = UserDefaults.standard.object(forKey: "av_suspend_tabs") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(suspendTabs, forKey: "av_suspend_tabs")
            if suspendTabs { trim(urgent: false) }
        }
    }
    @Published var normalTabs: [AvTab] = []
    @Published var privateTabs: [AvTab] = []
    @Published var isPrivate = false { didSet { bind() } }
    @Published var activeNormalID: UUID
    @Published var activePrivateID: UUID
    @Published var startSection: AvStartSection = .favorites
    @Published var favorites: [AvFavorite] = [] { didSet { save(favorites, "av_fav_v2") } }
    @Published var history: [AvHistoryEntry] = [] { didSet { save(history, "av_hist_v2") } }
    @Published var readingList: [AvReadingItem] = [] { didSet { save(readingList, "av_read_v2") } }
    @Published var adaptiveDark: Bool { didSet { UserDefaults.standard.set(adaptiveDark, forKey: "av_dark_v2"); allTabs.forEach { $0.applyDark(adaptiveDark) } } }
    @Published var isMobileMode = false { didSet { refreshSites(); scheduleSave() } }
    @Published var adBlocker: Bool { didSet { UserDefaults.standard.set(adBlocker, forKey: "av_ad_v1"); refreshSites() } }
    @Published var popupMode = AvPopupMode(rawValue: UserDefaults.standard.string(forKey: "av.popup.mode") ?? "") ?? .ask {
        didSet { UserDefaults.standard.set(popupMode.rawValue, forKey: "av.popup.mode") }
    }
    @Published var popup: AvPopup?
    @Published var rules = AvSiteRule.read() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: "av.site.rules") }
    }
    @Published var temporary: [String: AvSiteRule] = [:]
    @Published var counts: [String: AvCounts] = [:]
    private var nextPrompt = Date.distantPast

    func rule(_ host: String, _ priv: Bool) -> AvSiteRule {
        (priv ? temporary[host] : rules[host]) ?? AvSiteRule()
    }

    func setRule(_ host: String, _ value: AvSiteRule) {
        guard !host.isEmpty else { return }
        let item = value == AvSiteRule() ? nil : value
        if isPrivate { temporary[host] = item } else { rules[host] = item }
        refreshSites()
        for tab in currentTabs where tab.resident != nil { tab.configureScripts() }
    }

    func refreshSites() {
        for tab in allTabs {
            let previous = (tab.isAdBlock, tab.isMobile)
            tab.configureSite(tab.hostKey)
            if previous != (tab.isAdBlock, tab.isMobile), !tab.isStartPage {
                tab.reloadIfResident()
            }
        }
    }

    func countKey(_ tab: AvTab) -> String { (tab.isPrivate ? "p:" : "n:") + tab.hostKey }
    private func clearPrivateRules() {
        temporary.removeAll()
        counts = counts.filter { !$0.key.hasPrefix("p:") }
    }
    private func blocked(_ key: String) {
        blockedPopups += 1
        counts[key, default: AvCounts()].popups += 1
    }

    private func requestPopup(_ request: URLRequest, from tab: AvTab, direct: Bool) {
        guard activeTab === tab, !tab.isStartPage, !tab.hostKey.isEmpty,
              let url = request.url, ["https","http"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, let destination = url.host, !destination.isEmpty
        else { return }
        let mode = rule(tab.hostKey, tab.isPrivate).popup ?? popupMode
        let key = countKey(tab)
        guard mode != .block, popup == nil, Date() >= nextPrompt else { blocked(key); return }
        let item = AvPopup(source: tab.id, page: tab.pageID, host: tab.hostKey, key: key,
                           destination: destination, request: request)
        popup = item
        if mode == .allow && (direct || tab.opener == nil || !AvAdBlockerEngine.isAdURL(url)) {
            resolve(item, open: true)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.resolve(item, open: false)
        }
    }

    func resolve(_ item: AvPopup, open: Bool, remember: Bool = false) {
        guard popup?.id == item.id else { return }
        popup = nil
        nextPrompt = Date().addingTimeInterval(0.45)
        guard activeTab.id == item.source, activeTab.pageID == item.page,
              activeTab.hostKey == item.host, !activeTab.isStartPage else { blocked(item.key); return }
        if remember {
            var value = rule(item.host, isPrivate)
            value.popup = open ? .allow : .block
            setRule(item.host, value)
        }
        guard open else { blocked(item.key); return }
        let child = newTab()
        child.opener = item.source
        child.openPopup(item.request)
    }
    @Published var downloadPDFs: Bool { didSet { UserDefaults.standard.set(downloadPDFs, forKey: "av_pdf_v1"); allTabs.forEach { $0.downloadPDFs = downloadPDFs } } }
    @Published var showAllFavs = true
    @Published var showVideoPicker = false
    var pendingDL: AvPendingDownload? { dl.pending }
    @Published var blockedAds = 0
    @Published var blockedPopups = 0
    @Published var toastMsg: String?
    @Published var recentlyClosed: [AvClosedTabSnapshot] = []

    let dl: AvDownloadManager
    private var lifecycle = Set<AnyCancellable>()
    private var saveWork: DispatchWorkItem?
    private var trimWork: DispatchWorkItem?
    private var activeObs: AnyCancellable?
    private var toastWork: DispatchWorkItem?
    private var allTabs: [AvTab] { normalTabs + privateTabs }
    var currentTabs: [AvTab] { isPrivate ? privateTabs : normalTabs }
    var activeTab: AvTab { isPrivate ? (privateTabs.first(where: { $0.id == activePrivateID }) ?? privateTabs[0]) : (normalTabs.first(where: { $0.id == activeNormalID }) ?? normalTabs[0]) }

    init(dl: AvDownloadManager, records: AvLaunchRecords) {
        self.dl = dl
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback); try? AVAudioSession.sharedInstance().setActive(true)
        let d = UserDefaults.standard.bool(forKey: "av_dark_v2")
        let ad = UserDefaults.standard.object(forKey: "av_ad_v1") as? Bool ?? true
        let pdf = UserDefaults.standard.bool(forKey: "av_pdf_v1")
        adaptiveDark = d; adBlocker = ad; downloadPDFs = pdf
        AvAdBlockerEngine.shared.prepare { _ in }
        let n0 = AvTab(isPrivate: false, dark: d, mobile: false, adBlock: ad, downloadPDFs: pdf, dl: dl)
        let p0 = AvTab(isPrivate: true, dark: d, mobile: false, adBlock: ad, downloadPDFs: pdf, dl: dl)
        normalTabs = [n0]; privateTabs = [p0]; activeNormalID = n0.id; activePrivateID = p0.id
        loadData(records)
        if restoreSession, let archive = records.session, archive.pages.indices.contains(archive.selected) {
            isMobileMode = archive.mobile
            normalTabs = archive.pages.map { entry in
                let tab = AvTab(isPrivate: false, dark: d, mobile: archive.mobile, adBlock: ad, downloadPDFs: pdf, dl: dl)
                tab.restore(entry)
                tab.pinned = entry.pinned ?? false
                tab.group = entry.group ?? ""
                return tab
            }
            activeNormalID = normalTabs[archive.selected].id
        }
        allTabs.forEach { wire($0) }
        bind()
        let center = NotificationCenter.default
        Timer.publish(every: 30, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                if UIApplication.shared.applicationState == .active { self?.trim(urgent: false) }
            }.store(in: &lifecycle)
        center.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.saveSession() }.store(in: &lifecycle)
        center.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                if self?.saveWork != nil { self?.saveSession() }
                AvRecords.flush()
            }.store(in: &lifecycle)
        center.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.trim(urgent: false) }.store(in: &lifecycle)
        center.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in self?.trim(urgent: true) }.store(in: &lifecycle)
    }

    private func scheduleSave() {
        guard restoreSession else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveSession() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }

    private func saveSession() {
        saveWork?.cancel()
        saveWork = nil
        guard restoreSession, let index = normalTabs.firstIndex(where: { $0.id == activeNormalID }) else { return }
        guard !normalTabs.contains(where: { $0.isPrivate }) else { return }
        AvSession(pages: normalTabs.map { $0.page }, selected: index, mobile: isMobileMode).save()
    }

    func moveToFront(_ tab: AvTab) {
        var tabs = isPrivate ? privateTabs : normalTabs
        guard let index = tabs.firstIndex(where: { $0 === tab }), index > 0 else { return }
        tabs.remove(at: index)
        tabs.insert(tab, at: 0)
        if isPrivate { privateTabs = tabs } else { normalTabs = tabs; scheduleSave() }
    }

    func organize(_ selected: Set<UUID>, group: String? = nil, pin: Bool? = nil) {
        for t in currentTabs where selected.contains(t.id) {
            if let group { t.group = String(group.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48)) }
            if let pin { t.pinned = pin }
        }
        objectWillChange.send()
        scheduleSave()
    }
    func reorder(_ source: String?, to target: AvTab) -> Bool {
        var list = currentTabs
        guard let from = list.firstIndex(where: { $0.id.uuidString == source }),
              let to = list.firstIndex(where: { $0 === target }), from != to,
              list[from].pinned == target.pinned else { return false }
        let tab = list.remove(at: from)
        list.insert(tab, at: to)
        if isPrivate { privateTabs = list } else { normalTabs = list; scheduleSave() }
        return true
    }
    private func trim(urgent: Bool) {
        let current = activeTab
        let ordered = allTabs.sorted { $0.lastUsed > $1.lastUsed }
        if urgent { AvFaviconCache.shared.purgeMemory() }
        for tab in ordered.dropFirst(urgent ? 0 : 12) where urgent || tab !== current {
            tab.discardPreview()
        }
        guard suspendTabs else { return }
        let inactive = ordered.filter { $0 !== current && !$0.isStartPage && $0.resident != nil && (urgent || !$0.isPrivate) }
        let budget = UserDefaults.standard.object(forKey: "av.keepTabs") as? Int ?? 3
        let prefs = UserDefaults.standard
        let power = prefs.string(forKey: "av.energy") ?? "Auto"
        let saving = power == "On" || (power == "Auto" && ProcessInfo.processInfo.isLowPowerModeEnabled)
        let automatic = prefs.object(forKey: "av.autoBudget") as? Bool ?? true
        let capacity = max(1, min(6, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) - 2))
        let keep = saving ? 1 : (automatic ? capacity : budget)
        let minutes = prefs.object(forKey: "av.idle") as? Int ?? 5
        for (rank, tab) in inactive.enumerated() where dl.canRelease(tab.resident) {
            if !urgent && (tab.pinned || (rank < keep && (minutes == 0 || Date().timeIntervalSince(tab.lastUsed) < Double(minutes * 60)))) { continue }
            tab.suspendIfIdle { [weak self, weak tab] in
                guard let self, let tab else { return false }
                return self.suspendTabs && self.activeTab !== tab && self.dl.canRelease(tab.resident)
            }
        }
    }
    func showToast(_ msg: String) {
        toastWork?.cancel()
        withAnimation { toastMsg = msg }
        let w = DispatchWorkItem { [weak self] in withAnimation { self?.toastMsg = nil } }
        toastWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: w)
    }
    private func bind() {
        if let item = popup, item.source != activeTab.id {
            popup = nil
            blocked(item.key)
        }
        let selected = activeTab
        dl.focusedTab = selected
        selected.activate()
        dl.activeWebView = selected.resident
        scheduleSave()
        trimWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.trim(urgent: false) }
        trimWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        activeObs = activeTab.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }
    }
    @Published var loginSite = ""
    private var lastLoginPrompt = Date.distantPast
    private func wire(_ t: AvTab) {
        t.loginNotice = { [weak self, weak t] host in
            guard let self, let t, self.activeTab === t, !self.isPrivate, Date().timeIntervalSince(self.lastLoginPrompt) > 30 else { return }
            self.lastLoginPrompt = Date()
            self.loginSite = host
        }
        if !t.isPrivate { t.sessionChanged = { [weak self] in self?.scheduleSave() } }
        if !t.isPrivate { t.onHistory = { [weak self] ti, u in DispatchQueue.main.async { self?.recordHistory(ti, u) } } }
        t.deniedLocations = { [weak self, weak t] in
            guard let self, let t else { return [] }
            return (t.isPrivate ? self.temporary : self.rules).compactMap { $0.value.location == false ? $0.key : nil }
        }
        t.onTracker = { [weak self, weak t] in
            guard let self, let t else { return }
            self.counts[self.countKey(t), default: AvCounts()].trackers += 1
        }
        t.permissionRule = { [weak self, weak t] host in self?.rule(host, t?.isPrivate ?? true) ?? AvSiteRule() }
        t.onOpenPicker = { [weak self] in DispatchQueue.main.async { self?.showVideoPicker = true } }
        t.siteConfig = { [weak self, weak t] host in
            guard let self, let t else { return (true, false) }
            let value = self.rule(host, t.isPrivate)
            return (value.ads ?? self.adBlocker, value.desktop.map { !$0 } ?? self.isMobileMode)
        }
        t.onBlockedAd = { [weak self, weak t] in
            guard let self, let t else { return }
            self.blockedAds += 1
            if !t.isPrivate { AvWeek.add() }
            self.counts[self.countKey(t), default: AvCounts()].ads += 1
        }
        t.onPopup = { [weak self, weak t] request, direct in
            guard let self, let t else { return }
            self.requestPopup(request, from: t, direct: direct)
        }
        t.onConfirmDL = { [weak self] p in DispatchQueue.main.async { self?.dl.ask(p) } }
        t.onToast = { [weak self] m in DispatchQueue.main.async { self?.showToast(m) } }
    }
    func select(_ t: AvTab) { if isPrivate { activePrivateID = t.id } else { activeNormalID = t.id }; bind() }
    @discardableResult func newTab(_ priv: Bool? = nil) -> AvTab {
        let p = priv ?? isPrivate
        let t = AvTab(isPrivate: p, dark: adaptiveDark, mobile: isMobileMode, adBlock: adBlocker, downloadPDFs: downloadPDFs, dl: dl)
        wire(t); if p { privateTabs.append(t); activePrivateID = t.id } else { normalTabs.append(t); activeNormalID = t.id }; bind(); return t
    }
    func close(_ t: AvTab) {
        if !t.isPrivate && !t.isStartPage && !t.urlString.isEmpty {
            let entry = AvClosedTabSnapshot(
                title: t.title.isEmpty ? t.displayHost : t.title,
                url: t.urlString,
                isPrivate: t.isPrivate,
                isStartPage: false
            )
            recentlyClosed.removeAll { $0.url == entry.url && $0.isPrivate == entry.isPrivate }
            recentlyClosed.insert(entry, at: 0)
            if recentlyClosed.count > 10 { recentlyClosed = Array(recentlyClosed.prefix(10)) }
        }
        if t.isPrivate {
            privateTabs.removeAll { $0.id == t.id }
            if privateTabs.isEmpty { clearPrivateRules(); _ = newTab(true) }
            else if activePrivateID == t.id { activePrivateID = privateTabs.first(where: { $0.id == t.opener })?.id ?? privateTabs.last!.id }
        } else {
            normalTabs.removeAll { $0.id == t.id }
            if normalTabs.isEmpty { _ = newTab(false) }
            else if activeNormalID == t.id { activeNormalID = normalTabs.first(where: { $0.id == t.opener })?.id ?? normalTabs.last!.id }
        }
        bind()
    }
    func closeAll() {
        if isPrivate { clearPrivateRules(); privateTabs.removeAll(); _ = newTab(true) }
        else { normalTabs.removeAll(); _ = newTab(false) }
    }
    func closeOthers(keeping t: AvTab) {
        if t.isPrivate {
            privateTabs.removeAll { $0.id != t.id }
            activePrivateID = t.id
        } else {
            normalTabs.removeAll { $0.id != t.id }
            activeNormalID = t.id
        }
        bind()
    }
    @discardableResult
    func duplicate(_ t: AvTab) -> AvTab {
        let copy = newTab(t.isPrivate)
        if !t.isStartPage && !t.urlString.isEmpty {
            copy.loadInput(t.urlString)
        }
        copy.snapshot = t.snapshot
        return copy
    }
    func addFav(_ title: String, _ url: String) {
        let pal = ["#00A884","#E91E63","#FF6B00","#1E88E5","#F9A825","#8E24AA","#455A64","#D81B60"]
        guard let u = AvPolicy.favorite(url) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        favorites.append(.init(title: t.isEmpty ? u : t, url: u, colorHex: pal[favorites.count % pal.count]))
    }
    func addRead(_ t: String, _ u: String) { guard !u.isEmpty else { return }; readingList = [AvReadingItem(title: t.isEmpty ? u : t, url: u, addedDate: Date())] + readingList.filter { $0.url != u } }
    func recordHistory(_ t: String, _ u: String) { guard !u.isEmpty, u != "about:blank", history.first?.url != u else { return }; history = [AvHistoryEntry(title: t, url: u, date: Date())] + Array(history.prefix(199)) }
    private var restoringLists = false
    private var invalidLists = Set<String>()

    private func loadData(_ records: AvLaunchRecords) {
        invalidLists = records.invalidLists
        restoringLists = true
        defer { restoringLists = false }
        if let v = records.favorites { favorites = v }
        else { favorites = [.init(title: "Google", url: "https://www.google.com", colorHex: "#1E88E5"), .init(title: "YouTube", url: "https://www.youtube.com", colorHex: "#E91E63"), .init(title: "GitHub", url: "https://github.com", colorHex: "#2D333B"), .init(title: "Wikipedia", url: "https://www.wikipedia.org", colorHex: "#546E7A"), .init(title: "123Apps", url: "https://123apps.com", colorHex: "#29B6F6"), .init(title: "TinyWow", url: "https://tinywow.com", colorHex: "#3949AB"), .init(title: "Instagram", url: "https://www.instagram.com", colorHex: "#D81B60"), .init(title: "ChatGPT", url: "https://chatgpt.com", colorHex: "#00A884")] }
        if let v = records.history { history = v }
        if let v = records.reading { readingList = v }
    }
    private func save<T: Encodable>(_ v: T, _ k: String) {
        guard !restoringLists, !invalidLists.contains(k) else { return }
        if let data = try? JSONEncoder().encode(v) { AvRecords.write(data, k) }
    }
}

// MARK: - UIKit Bridges

private struct AvWebViewBox: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.backgroundColor = .clear; put(webView, v); return v }
    func updateUIView(_ v: UIView, context: Context) { if v.subviews.first !== webView { v.subviews.forEach { $0.removeFromSuperview() }; put(webView, v) } }
    private func put(_ w: WKWebView, _ c: UIView) {
        w.removeFromSuperview(); w.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(w)
        NSLayoutConstraint.activate([w.topAnchor.constraint(equalTo: c.topAnchor), w.bottomAnchor.constraint(equalTo: c.bottomAnchor), w.leadingAnchor.constraint(equalTo: c.leadingAnchor), w.trailingAnchor.constraint(equalTo: c.trailingAnchor)])
    }
}

private struct AvAddressField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var onCommit: () -> Void
    var onTyping: ((String) -> Void)? = nil

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.delegate = context.coordinator
        tf.textColor = .white
        tf.tintColor = .systemBlue
        tf.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16), maximumPointSize: 24)
        tf.adjustsFontForContentSizeCategory = true
        tf.keyboardType = .webSearch
        tf.returnKeyType = .go
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.clearButtonMode = .whileEditing
        tf.attributedPlaceholder = NSAttributedString(
            string: "Search or enter website name",
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.6)]
        )
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.addTarget(context.coordinator, action: #selector(Coordinator.chg(_:)), for: .editingChanged)
        return tf
    }

    func updateUIView(_ tf: UITextField, context: Context) {
        if tf.text != text { tf.text = text }
        if isFocused && !tf.isFirstResponder {
            DispatchQueue.main.async { tf.becomeFirstResponder() }
        } else if !isFocused && tf.isFirstResponder {
            DispatchQueue.main.async { tf.resignFirstResponder() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var p: AvAddressField
        init(_ p: AvAddressField) { self.p = p }

        @objc func chg(_ tf: UITextField) {
            let val = tf.text ?? ""
            p.text = val
            p.onTyping?(val)
        }

        func textFieldShouldClear(_ tf: UITextField) -> Bool {
            p.text = ""
            p.onTyping?("")
            return true
        }

        func textFieldDidBeginEditing(_ tf: UITextField) {
            DispatchQueue.main.async {
                if !self.p.isFocused { self.p.isFocused = true }
                tf.selectAll(nil)
            }
        }

        func textFieldDidEndEditing(_ tf: UITextField) {
            DispatchQueue.main.async {
                if self.p.isFocused { self.p.isFocused = false }
            }
        }

        func textFieldShouldReturn(_ tf: UITextField) -> Bool {
            p.onCommit()
            tf.resignFirstResponder()
            return true
        }
    }
}

private struct AvShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
private struct AvExportPicker: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController { let p = UIDocumentPickerViewController(forExporting: [url], asCopy: true); p.shouldShowFileExtensions = true; return p }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
}
private struct AvQuickLookSheet: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coord { Coord(url) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let ql = QLPreviewController(); ql.dataSource = context.coordinator
        ql.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: context.coordinator, action: #selector(Coord.close))
        let nav = UINavigationController(rootViewController: ql); context.coordinator.nav = nav; return nav
    }
    func updateUIViewController(_ vc: UINavigationController, context: Context) {}
    final class Coord: NSObject, QLPreviewControllerDataSource {
        let url: URL
        weak var nav: UINavigationController?
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
        @objc func close() { nav?.dismiss(animated: true) }
    }
}
private struct AvAVPlayerSheet: UIViewControllerRepresentable {
    let url: URL
    let startAt: Double
    final class Coord { var srv: AvLocalTSServer?; deinit { srv?.stop() } }
    func makeCoordinator() -> Coord { Coord() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback); try? AVAudioSession.sharedInstance().setActive(true)
        let vc = AVPlayerViewController(); var playURL = url
        if AvMediaValidator.inspectFile(url) == .mpegTS || url.pathExtension.lowercased() == "ts" {
            let s = AvLocalTSServer(); if let hls = s.start(for: url) { context.coordinator.srv = s; playURL = hls }
        }
        let pl = AVPlayer(url: playURL)
        vc.allowsPictureInPicturePlayback = true
        vc.player = pl
        if startAt > 0 { pl.seek(to: CMTime(seconds: startAt, preferredTimescale: 600)) }
        pl.play()
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coord) { vc.player?.pause(); vc.player = nil; coordinator.srv?.stop(); coordinator.srv = nil }
}

private struct AvPlayerRouterSheet: View {
    @State private var order: [URL]?
    private var queue: [URL] { order ?? playlist }
    let url: URL
    let playlist: [URL]
    @State private var selected: URL?
    @State private var nativeTime: Double?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let file = selected ?? url
        if let nativeTime {
            ZStack(alignment: .topTrailing) {
                AvAVPlayerSheet(url: file, startAt: nativeTime).ignoresSafeArea()
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent).padding()
            }
        } else {
            AvCinema(url: file, native: (AvFile.needsVLC(file) || !AvFile.vidExts.contains(file.pathExtension.lowercased())) ? nil : { seconds in nativeTime = seconds }, next: {
                if let index = queue.firstIndex(of: file), queue.indices.contains(index + 1) {
                    selected = queue[index + 1]
                } else { dismiss() }
            }, queue: queue, reorder: { order = $0 }, choose: { selected = $0 }).id(file)
        }
    }
}

private enum AvSearchProvider: String, CaseIterable {
    case google = "Google", duck = "DuckDuckGo", bing = "Bing"
    static var current: Self { Self(rawValue: UserDefaults.standard.string(forKey: "av.search") ?? "") ?? .google }
    func url(_ query: String) -> URL? {
        let base: String
        switch self {
        case .google: base = "https://www.google.com/search"
        case .duck: base = "https://duckduckgo.com/"
        case .bing: base = "https://www.bing.com/search"
        }
        var parts = URLComponents(string: base)
        parts?.queryItems = [URLQueryItem(name: "q", value: query)]
        return parts?.url
    }
}

enum AvPopupMode: String, CaseIterable, Codable {
    case ask = "Ask Every Time", allow = "Allow in New Tab", block = "Block All"
}

private enum AvWeek {
    static let key = "av.weekly.ads"
    static var days: [String: Int] {
        let now = Calendar.current.startOfDay(for: Date())
        let start = Calendar.current.date(byAdding: .day, value: -6, to: now) ?? now
        return (UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]).filter {
            (Double($0.key) ?? 0) >= start.timeIntervalSince1970
        }
    }
    static var count: Int { days.values.reduce(0,+) }
    static func reset() { UserDefaults.standard.removeObject(forKey: key) }
    static func add() {
        var values = days
        values[String(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970), default: 0] += 1
        UserDefaults.standard.set(values, forKey: key)
    }
}

struct AvSiteRule: Codable, Equatable {
    var popup: AvPopupMode?
    var ads: Bool?
    var desktop: Bool?
    var camera: Bool?
    var microphone: Bool?
    var location: Bool?

    static func read() -> [String: AvSiteRule] {
        guard let data = UserDefaults.standard.data(forKey: "av.site.rules") else { return [:] }
        return (try? JSONDecoder().decode([String: AvSiteRule].self, from: data)) ?? [:]
    }
}

struct AvCounts {
    var trackers = 0
    var ads = 0
    var popups = 0
}

struct AvPopup: Identifiable {
    let id = UUID()
    let source: UUID
    let page: UUID
    let host: String
    let key: String
    let destination: String
    let request: URLRequest
}

private struct AvPopupPicker: View {
    @ObservedObject var vm: AvBrowserStore
    var body: some View {
        Picker("Pop-ups", selection: $vm.popupMode) {
            ForEach(AvPopupMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
        }
    }
}

private struct AvPopupPill: View {
    @State private var countdown = false
    @ObservedObject var vm: AvBrowserStore
    let item: AvPopup
    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func choice(_ open: Bool) -> some View {
        Button {
            if UserDefaults.standard.object(forKey: "av.design.haptics") as? Bool ?? true { UISelectionFeedbackGenerator().selectionChanged() }
            vm.resolve(item, open: open)
        } label: {
            Text(open ? "Open ↗" : "Block")
                .font(.subheadline.bold()).foregroundColor(open ? .black : .white)
                .padding(.horizontal, 13).frame(minHeight: 36)
                .background(open ? Color.mint : Color.white.opacity(0.2), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(open ? "Always allow from \(item.host)" : "Always block from \(item.host)") {
                vm.resolve(item, open: open, remember: true)
            }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Open pop-up?").font(.subheadline.bold())
                Text(item.destination).font(.caption).opacity(0.84).truncationMode(.middle)
            }.frame(maxWidth: .infinity, alignment: .leading)
            choice(false)
            choice(true)
        }
        .lineLimit(1).minimumScaleFactor(0.76)
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 6)
        .foregroundColor(.white)
        .background(Color(white: 0.12).opacity(0.96), in: Capsule())
        .overlay(alignment: .bottomLeading) {
            if !reduced {
                GeometryReader { proxy in
                    Capsule().fill(Color.mint).frame(width: max(0, proxy.size.width - 44), height: 2)
                        .scaleEffect(x: countdown ? 0 : 1, y: 1, anchor: .leading)
                        .offset(x: 22, y: max(0,proxy.size.height - 4))
                }.allowsHitTesting(false)
            }
        }.onAppear { withAnimation(.linear(duration: 5)) { countdown = true } }
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        .offset(x: offset)
        .opacity(max(0, 1 - Double(abs(offset)) / 310))
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .onChanged { drag in
                if abs(drag.translation.width) > abs(drag.translation.height) { offset = drag.translation.width }
            }
            .onEnded { drag in
                let dx = drag.translation.width
                if abs(dx) > abs(drag.translation.height) && (abs(dx) > 58 || abs(drag.predictedEndTranslation.width) > 125) {
                    withAnimation(reduced ? nil : .easeOut(duration: 0.15)) { offset = dx < 0 ? -500 : 500 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { vm.resolve(item, open: false) }
                } else {
                    withAnimation(.easeOut(duration: 0.16)) { offset = 0 }
                }
            })
        .accessibilityAction(.escape) { vm.resolve(item, open: false) }
    }
}

private struct AvSiteControls: View {
    @ObservedObject var vm: AvBrowserStore
    let host: String
    private var value: AvSiteRule { vm.rule(host, vm.isPrivate) }
    private func denied(_ key: WritableKeyPath<AvSiteRule,Bool?>) -> Binding<Bool> {
        Binding(get: { value[keyPath: key] == false }, set: { block in
            var updated = value
            updated[keyPath: key] = block ? false : nil
            vm.setRule(host,updated)
        })
    }
    private func field<T>(_ key: WritableKeyPath<AvSiteRule, T?>, _ fallback: T) -> Binding<T> {
        Binding(get: { value[keyPath: key] ?? fallback }, set: { newValue in
            var updated = value
            updated[keyPath: key] = newValue
            vm.setRule(host, updated)
        })
    }
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Pop-ups")
                Spacer()
                Menu {
                    Button("Use Browser Default") {
                        var updated = value
                        updated.popup = nil
                        vm.setRule(host, updated)
                    }
                    ForEach(AvPopupMode.allCases, id: \.self) { mode in
                        Button(mode.rawValue) { field(\.popup, vm.popupMode).wrappedValue = mode }
                    }
                } label: {
                    HStack {
                        Text((value.popup ?? vm.popupMode).rawValue)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }
            }
            Divider()
            Toggle("Block Ads", isOn: field(\.ads, vm.adBlocker))
            Toggle("Desktop Site", isOn: field(\.desktop, !vm.isMobileMode))
            DisclosureGroup("Permissions") {
                Toggle("Block Camera", isOn: denied(\.camera))
                Toggle("Block Microphone", isOn: denied(\.microphone))
                Toggle("Hide Location API", isOn: denied(\.location))
                Text("Reload to apply changes. iOS controls permission prompts. Location hiding applies to page scripts only.").font(.caption)
            }
            if value != AvSiteRule() {
                Button("Reset Website Settings") { vm.setRule(host, AvSiteRule()) }.font(.footnote)
            }
        }
    }
}

private struct AvPermissionsOverlay: View {
    @ObservedObject var vm: AvBrowserStore
    @Binding var panel: Bool
    @Binding var settings: Bool
    private var host: String { vm.activeTab.hostKey }
    private var stats: AvCounts { vm.counts[vm.countKey(vm.activeTab)] ?? AvCounts() }

    var body: some View {
        VStack(spacing: 0) {
            if let item = vm.popup, item.source == vm.activeTab.id, item.page == vm.activeTab.pageID,
               item.host == host {
                AvPopupPill(vm: vm, item: item).id(item.id).transition(.opacity)
            } else if panel && !host.isEmpty {
                VStack(spacing: 12) {
                    HStack {
                        Image(systemName: "shield").foregroundColor(.teal)
                        Text(host).font(.headline).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { panel = false } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                            .accessibilityLabel("Close website settings")
                    }
                    Divider()
                Label(vm.activeTab.resident?.hasOnlySecureContent == true && vm.activeTab.resident?.url?.scheme == "https" ? "HTTPS • secure content" : "Secure connection unconfirmed", systemImage: "lock").font(.caption)
                    AvSiteControls(vm: vm, host: host)
                    Text("\(stats.ads) ads · \(stats.trackers) tracking frames · \(stats.popups) pop-ups blocked")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        .padding(8).background(Color.secondary.opacity(0.1), in: Capsule())
                    Button { panel = false; settings = true } label: { Label("All Settings", systemImage: "gearshape") }
                }
                .padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                .shadow(color: .black.opacity(0.16), radius: 12)
            }
        }
        .animation(.easeOut(duration: 0.18), value: vm.popup?.id)
        .onChange(of: host) { _ in panel = false }
        .onDisappear { panel = false }
    }
}

private struct AvPrivacySettings: View {
    @ObservedObject var vm: AvBrowserStore
    @State private var clearing = ""
    @State private var busy = false
    var body: some View {
        Form {
            Section {
                ForEach(["History", "Cookies", "Cache", "All Website Data"], id: \.self) { name in
                    Button("Clear \(name)", role: .destructive) { clearing = name }
                }.disabled(busy)
                if busy { ProgressView() }
            } footer: { Text("Applies to normal browsing. Clearing cookies can sign you out of websites.") }
            Section("Protection") {
                LabeledContent("Ads Blocked", value: String(vm.blockedAds))
                LabeledContent("Pop-ups Blocked", value: String(vm.blockedPopups))
                Button("Reset Counters") { AvWeek.reset(); vm.counts.removeAll(); vm.blockedAds = 0; vm.blockedPopups = 0 }
            }
        }
        .navigationTitle("Browsing Data")
        .confirmationDialog("Clear \(clearing)?", isPresented: Binding(get: { !clearing.isEmpty }, set: { if !$0 { clearing = "" } }), titleVisibility: .visible, presenting: clearing) { name in
            Button("Clear \(name)", role: .destructive) {
                if name == "History" {
                    vm.history.removeAll()
                    vm.recentlyClosed.removeAll()
                } else {
                    busy = true
                    let all = name == "All Website Data"
                    if all { URLCache.shared.removeAllCachedResponses(); HTTPCookieStorage.shared.removeCookies(since: .distantPast) }
                    let types: Set<String> = all ? WKWebsiteDataStore.allWebsiteDataTypes() : name == "Cookies" ? [WKWebsiteDataTypeCookies] : [WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache]
                    WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
                        if all { vm.normalTabs.forEach { if !$0.isStartPage { $0.reloadIfResident() } } }
                        busy = false
                    }
                }
            }
        }
    }
}

private struct AvSettingsSheet: View {
    @AppStorage("cinema.autoPiP") private var autoPiP = false
    @AppStorage("cinema.background") private var audioBackground = false
    @AppStorage("cinema.rate") private var speedDefault = 1.0
    @AppStorage("cinema.language") private var audioPreference = ""
    @AppStorage("av.autoBudget") private var automatic = true
    @AppStorage("av.idle") private var idle = 5
    @AppStorage("av.energy") private var energy = "Auto"
    @AppStorage("av.lessMotion") private var lessMotion = false
    @AppStorage("av.noFraudWarnings") private var noWarnings = false
    @State private var resetSection = ""
    private var profile: String {
        if vm.adBlocker && !noWarnings {
            if strict && clean && vm.popupMode == .block { return "Strict" }
            if !strict && clean && vm.popupMode == .ask { return "Standard" }
        }
        return "Custom"
    }
    private func protection(_ name: String) {
        guard name != "Custom" else { return }
        vm.adBlocker = true
        noWarnings = false
        clean = true
        strict = name == "Strict"
        vm.popupMode = strict ? .block : .ask
    }
    private var advanced: some View {
        Form {
            Section("Reset one category") {
                ForEach(["Performance","Web protection","Playback","Search"], id: \.self) { section in
                    Button(section, role: .destructive) { resetSection = section }
                }
            }
            Text("Website exceptions, files, logins and saved tabs are kept.").font(.footnote)
        }.confirmationDialog("Reset \(resetSection)?", isPresented: Binding(get: { !resetSection.isEmpty },set: { if !$0 { resetSection = "" } }), titleVisibility: .visible, presenting: resetSection) { value in
            Button("Reset", role: .destructive) {
                switch value {
                case "Performance": automatic = true; idle = 5; keep = 3; energy = "Auto"; lessMotion = false
                case "Web protection": protection("Standard")
                case "Playback": resume = true; next = false
                case "Search": provider = .google; remoteSuggestions = false
                default: break
                }
            }
        }
    }
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: AvBrowserStore
    @State private var search = ""
    @State private var customize = false
    @AppStorage("av.remoteSuggestions") private var remoteSuggestions = false
    @AppStorage("av.search") private var provider = AvSearchProvider.google
    @AppStorage("cinema.resume") private var resume = true
    @AppStorage("cinema.next") private var next = false
    var palette = AvPalette()
    private var accent: Color { palette.accent }
    private func matches(_ text: String) -> Bool { search.isEmpty || text.localizedCaseInsensitiveContains(search) }

    @AppStorage("av.keepTabs") private var keep = 3
    @AppStorage("av.strict") private var strict = false
    @AppStorage("av.cleanLinks") private var clean = false
    @ObservedObject private var lock = AvLock.shared
    @State private var reset = false

    private func detail(_ name: String) -> String {
        switch name {
        case "Appearance": return palette.theme.title
        case "Browsing": return provider.rawValue
        case "Tabs & Sessions": return vm.restoreSession ? "Restore" : "Fresh start"
        case "App Lock": return lock.enabled ? "On" : "Off"
        case "Website Permissions": return String((vm.isPrivate ? vm.temporary : vm.rules).count)
        case "Video Player": return resume ? "Resume" : ""
        default: return ""
        }
    }

    private func card(_ title: String, _ status: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.title2).foregroundColor(accent)
            Text(title).font(AvDesign.title)
            Text(status).font(.footnote).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(accent.opacity(0.11), in: AvDesign.card)
    }

    @ViewBuilder private func row<Destination: View>(_ name: String, _ symbol: String, _ color: Color, _ keywords: String = "", @ViewBuilder destination: () -> Destination) -> some View {
        if matches(name + " " + keywords) {
            NavigationLink {
                destination().safeAreaInset(edge: .top, spacing: 0) {
                        HStack(spacing: 12) {
                            Image(systemName: symbol).font(.title2).accessibilityHidden(true)
                            Text(name).font(.headline)
                            Spacer()
                        }.padding().foregroundColor(.white)
                        .background(LinearGradient(colors: [color, .indigo], startPoint: .leading, endPoint: .trailing))
                        .clipShape(AvDesign.card).padding(.horizontal).padding(.vertical, 6)
                    }.navigationBarTitleDisplayMode(.inline)
            } label: {
                Label {
                    LabeledContent(name, value: detail(name))
                } icon: {
                    Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
                        .frame(width: 29, height: 29).background(color.gradient, in: AvDesign.tile)
                }
            }
        }
    }

    private var browser: some View {
        Section("General") {
            row("Appearance", "paintpalette.fill", .purple, "theme wallpaper homepage dark toolbar") {
                Form {
                    Button("Customize Homepage & Toolbar") { customize = true }
                    Toggle("Adaptive Dark Mode", isOn: $vm.adaptiveDark)
                }.sheet(isPresented: $customize) { AvCustomize() }
            }
            row("Browsing", "safari", .blue, "mobile desktop search engine Google suggestions") {
                Form {
                    Toggle("Mobile Mode", isOn: $vm.isMobileMode)
                    if provider == .google { Toggle("Google Search Suggestions", isOn: $remoteSuggestions) }
                    Picker("Search Engine", selection: $provider) {
                        ForEach(AvSearchProvider.allCases, id: \.self) { engine in Text(engine.rawValue).tag(engine) }
                    }
                }
            }
            row("Tabs & Sessions", "square.on.square", .cyan, "restore suspend memory low power battery performance timer reduce motion pin group") {
                Form {
                    Section {
                        Toggle("Restore Normal Tabs on Launch", isOn: $vm.restoreSession)
                        Toggle("Suspend Inactive Tabs", isOn: $vm.suspendTabs)
                        if vm.suspendTabs {
                        Toggle("Automatic memory budget", isOn: $automatic)
                        if !automatic {
                            Stepper("Keep \(keep) inactive tabs ready", value: $keep, in: 0...8)
                        }
                        Picker("Suspend after", selection: $idle) {
                            Text("Budget only").tag(0)
                            ForEach([1,5,10,15,30,60], id: \.self) { Text("\($0) min").tag($0) }
                        }
                        Picker("Battery saver", selection: $energy) {
                            ForEach(["Auto","On","Off"], id: \.self) { Text($0) }
                        }
                        Toggle("Reduce Motion", isOn: $lessMotion)
                        Text("Eligible tabs can reload after the timer or when over budget. Pinned tabs are kept unless memory is low.").font(.caption).foregroundStyle(.secondary)
                        }
                    } footer: { Text("Private tabs are never saved. Suspended pages reload and may lose unsaved changes or navigation history.") }
                }
            }
        }
    }

    private var privacy: some View {
        Section("Privacy & Security") {
            row("App Lock", "lock.fill", .indigo, "face ID passcode touch") { AvLockSettings() }
            row("Passwords", "key.fill", .orange, "vault autofill login generator") { AvPasswords() }
            row("Web Protection", "shield.fill", .green, "blocker tracking https http clean links ads pop-ups standard strict custom fraud warnings") {
                Form {
                    Section {
                        Label("\(AvWeek.count) ads blocked in 7 days", systemImage: "shield.lefthalf.filled").font(.headline)
                        LabeledContent("Known tracking frames blocked", value: String(vm.counts.values.reduce(0) { $0 + $1.trackers }))
                    Text("This session only. Includes observed blocked frames from known tracking domains.").font(.caption).foregroundStyle(.secondary)
                    Picker("Protection", selection: Binding(get: { profile }, set: protection)) {
                            ForEach(["Standard","Strict","Custom"], id: \.self) { Text($0) }
                        }.pickerStyle(.segmented)
                        Text("Adjust any switch for custom protection. Strict blocks pop-ups and HTTP navigation.").font(.caption)
                    }
                    Section("Defaults") {
                        Toggle("Fraud Warnings on New Tabs", isOn: Binding(get: { !noWarnings }, set: { noWarnings = !$0 }))
                        Toggle("Ad Blocker", isOn: $vm.adBlocker)
                        AvPopupPicker(vm: vm)
                    }
                    Section {
                        Toggle("Block HTTP Page Navigation", isOn: $strict)
                        Toggle("Remove Tracking Parameters", isOn: $clean)
                    } footer: { Text("Cleans common campaign tags from typed addresses and ordinary links. Turn off if a link stops working. HTTP blocking applies to top-level pages.") }
                }
            }
            row("Website Permissions", "hand.raised.fill", .green, "pop-ups ads sites camera microphone location") {
                List {
                    Section {
                        let hosts = (vm.isPrivate ? vm.temporary : vm.rules).keys.sorted()
                        if hosts.isEmpty { Text("No custom permissions").foregroundStyle(.secondary) }
                        ForEach(hosts, id: \.self) { host in
                            NavigationLink(host) { Form { AvSiteControls(vm: vm, host: host) }.navigationTitle(host) }
                                .swipeActions { Button("Reset", role: .destructive) { vm.setRule(host, AvSiteRule()) } }
                        }
                    } footer: {
                        Text(vm.isPrivate ? "Private rules expire when all private tabs close." : "Use the address bar shield to customize a website.")
                    }
                }
            }
            row("Clear Browsing Data", "trash.fill", .red, "history cookies cache counters") {
                AvPrivacySettings(vm: vm)
            }
        }
    }

    private var media: some View {
        Section("Files & Media") {
            row("Storage", "internaldrive.fill", .teal, "large files space size cleanup") { AvFilesGate { AvStoragePanel(dl: vm.dl, vm: vm) } }
            row("Downloads", "arrow.down.to.line", .blue, "PDF wifi queue simultaneous") {
                Form {
                    Toggle("Download PDFs Instead of Viewing", isOn: $vm.downloadPDFs)
                    AvQueueOptions(dl: vm.dl)
                }
            }
            row("Video Player", "play.fill", .purple, "resume next autoplay PiP picture in picture speed background audio language") {
                Form {
                    Toggle("Remember Playback Position", isOn: $resume)
                    Toggle("Automatically Play Next", isOn: $next)
                    Toggle("Picture in Picture on Exit", isOn: $autoPiP)
                    Toggle("Background Audio", isOn: $audioBackground)
                    Picker("Default Speed", selection: $speedDefault) {
                        ForEach([0.25,0.5,0.75,1,1.25,1.5,1.75,2,2.5,3], id: \.self) { speed in
                            Text(String(format: "%g×", speed)).tag(speed)
                        }
                    }
                    Picker("Preferred Audio", selection: $audioPreference) {
                        Text("File default").tag("")
                        ForEach(["English","Hindi","Punjabi","Tamil","Telugu","Spanish","French"], id: \.self) { Text($0).tag($0) }
                    }
                }
            }
        }

    }

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty {
                    NavigationLink {
                        Form {
                            Toggle("Ad Blocker", isOn: $vm.adBlocker)
                            AvPopupPicker(vm: vm)
                            NavigationLink("Review Website Data") { AvPrivacySettings(vm: vm) }
                        }.navigationTitle("Protection Summary")
                    } label: {
                        HStack(spacing: 16) {
                            Image(systemName: vm.adBlocker ? "shield.checkered" : "shield").font(.largeTitle)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Avenger").font(.title2.bold())
                                Text(vm.isPrivate ? "Private browsing" : "Normal browsing").font(.subheadline)
                                Text(lock.enabled ? "App lock on" : "App lock off").font(.caption.bold())
                            }
                        }.foregroundColor(.white).padding(.vertical, 10)
                    }.listRowBackground(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                if matches("Pop-ups Ad Blocker Protection ask allow block") {
                    HStack(spacing: 10) {
                        Menu { AvPopupPicker(vm: vm) } label: { card("Pop-ups", vm.popupMode.rawValue, "arrow.up.right.square") }
                        Button { vm.adBlocker.toggle() } label: { card("Ad Blocker", vm.adBlocker ? "On" : "Off", "shield") }
                    }.buttonStyle(.plain).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                browser
                privacy
                media
                if !search.isEmpty && !["appearance theme wallpaper homepage dark toolbar","browsing mobile desktop search engine google suggestions","tabs sessions restore suspend memory low power battery performance timer reduce motion pin group","app lock face id passcode touch","passwords vault autofill login generator","web protection blocker tracking https http clean links ads pop-ups standard strict custom fraud warnings","website permissions pop-ups ads sites camera microphone location","clear browsing data history cookies cache counters","storage large files space size cleanup","downloads pdf wifi queue simultaneous","video player resume next autoplay","advanced reset preferences performance web protection playback search","siri & shortcuts voice automation private tab website downloads","about avenger version build vlc"].contains(where: { matches($0) }) {
                    Label("No settings found", systemImage: "magnifyingglass").foregroundStyle(.secondary)
                }
                Section {
                    row("Advanced", "slider.horizontal.3", .gray, "reset preferences performance web protection playback search") { advanced }
                    row("Reset Preferences", "arrow.counterclockwise", .orange, "defaults") {
                        Form {
                            Button("Reset Search and Playback", role: .destructive) { reset = true }
                            Text("Restores Google, disables online suggestions and autoplay, and enables playback resume. Your data stays in place.").font(.footnote)
                        }.confirmationDialog("Reset search and playback?", isPresented: $reset) {
                            Button("Reset", role: .destructive) { provider = .google; remoteSuggestions = false; resume = true; next = false }
                        }
                    }
                    row("Siri & Shortcuts", "waveform.circle.fill", .indigo, "voice automation private tab website downloads") { AvShortcutsGuide() }
                    row("About Avenger", "info.circle", .teal, "version build VLC") {
                        Form {
                            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
                            LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-")
                            #if canImport(VLCKit)
                            LabeledContent("Media Engine", value: "VLCKit")
                            #endif
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.tint(accent)
    }
}

private struct AvQueueOptions: View {
    @ObservedObject var dl: AvDownloadManager
    var body: some View {
        Section("App-managed transfers") {
            Toggle("Wi-Fi Only", isOn: $dl.wifiOnly)
            Stepper("Simultaneous downloads: \(dl.limit)", value: $dl.limit, in: 1...6)
            Button("Rescan Download Folder") { dl.rescan() }
        }
    }
}

private enum AvCacheSize {
    static func measure(_ fm: FileManager) -> Int64? {
        var webBytes: Int64?
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let keys: [URLResourceKey] = [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
            for path in ["WebKit", (Bundle.main.bundleIdentifier ?? "Avenger") + "/WebKit"] {
                let root = caches.appendingPathComponent(path, isDirectory: true)
                guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
                for case let file as URL in iterator {
                    guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true, let length = v.fileSize else { continue }
                    webBytes = (webBytes ?? 0) + Int64(length)
                }
            }
        }
        return webBytes
    }
}

private struct AvSiteStorage: View {
    @State private var records: [WKWebsiteDataRecord] = []
    @State private var selected: WKWebsiteDataRecord?
    @State private var query = ""
    @State private var busy = false
    private let store = WKWebsiteDataStore.default()
    private func refresh() {
        busy = true
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { rows in
            records = rows.sorted { $0.displayName < $1.displayName }
            busy = false
        }
    }
    private func remove(_ row: WKWebsiteDataRecord, types: Set<String>) {
        busy = true
        store.removeData(ofTypes: types, for: [row]) { refresh() }
    }
    var body: some View {
        List {
            if busy { ProgressView() }
            else if records.isEmpty { Text("No website data") }
            ForEach(records.filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) }, id: \.displayName) { row in
                Button { selected = row } label: {
                    VStack(alignment: .leading) {
                        Text(row.displayName).font(.headline)
                        Text(row.dataTypes.contains(WKWebsiteDataTypeCookies) ? "Includes cookies" : "Website storage").font(.caption).foregroundStyle(.secondary)
                    }
                }.disabled(busy)
            }
        }.navigationTitle("Website Data").searchable(text: $query).onAppear(perform: refresh)
        .confirmationDialog(selected?.displayName ?? "Website", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), titleVisibility: .visible, presenting: selected) { row in
            Button("Clear cache", role: .destructive) { remove(row, types: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]) }
            Button("Delete cookies", role: .destructive) { remove(row, types: [WKWebsiteDataTypeCookies]) }
            Button("Delete all site data", role: .destructive) { remove(row, types: row.dataTypes) }
        } message: { _ in Text("Removing cookies or site data may sign you out of this site.") }
    }
}

private struct AvStoragePanel: View {
    @ObservedObject var dl: AvDownloadManager
    @ObservedObject var vm: AvBrowserStore
    @State private var pending: AvDownloadItem?
    @State private var sizes = [UUID:Int64]()
    @State private var duplicate = Set<UUID>()
    @State private var cache = 0
    @State private var webCache: Int64?
    @State private var cookies = 0
    @State private var scanning = false
    @State private var stale: [URL] = []
    @State private var clear = false
    @State private var notice = ""
    private func size(_ file: AvDownloadItem) -> Int64 { max(0,sizes[file.id] ?? file.totalBytes) }
    private var files: [AvDownloadItem] {
        dl.items.filter { $0.status == .completed }.sorted { size($0) > size($1) }
    }
    private func bytes(_ category: AvCategory) -> Int64 {
        files.filter { category == .all || $0.category == category }.reduce(Int64(0)) { $0 + size($1) }
    }
    private func scan() {
        guard !scanning else { return }
        scanning = true
        let paths = files.map { ($0.id, dl.fileURL(for: $0)) }
        let scratch = dl.partDir
        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: [WKWebsiteDataTypeDiskCache,WKWebsiteDataTypeMemoryCache]) { cache = $0.count }
        store.httpCookieStore.getAllCookies { cookies = $0.count }
        Task { @MainActor in
            let report = await Task.detached(priority: .utility) { () -> ([UUID:Int64],Set<UUID>,[URL],Int64?) in
                var measured = [UUID:Int64]()
                var candidates = [Int64:[URL]]()
                var matching = Set<UUID>()
                let fm = FileManager.default
                for (id,url) in paths {
                    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey]),
                          values.isRegularFile == true, values.isSymbolicLink != true, let n = values.fileSize else { measured[id] = 0; continue }
                    let bytes = Int64(n)
                    measured[id] = bytes
                    if candidates[bytes,default:[]].contains(where: { $0 != url && fm.contentsEqual(atPath: $0.path, andPath: url.path) }) {
                        matching.insert(id)
                    } else { candidates[bytes,default:[]].append(url) }
                }
                let old = ((try? fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).filter { url in
                    guard url.pathExtension == "tmp", let v = try? url.resourceValues(forKeys: [.contentModificationDateKey,.isRegularFileKey,.isSymbolicLinkKey]),
                          v.isRegularFile == true, v.isSymbolicLink != true, let date = v.contentModificationDate else { return false }
                    return date.timeIntervalSinceNow < -604800
                }
                let webBytes = AvCacheSize.measure(fm)
                return (measured,matching,old,webBytes)
            }.value
            webCache = report.3; sizes = report.0; duplicate = report.1; stale = report.2; scanning = false
        }
    }
    private func row(_ file: AvDownloadItem) -> some View {
        VStack(alignment: .leading) {
            Text(file.localFileName).lineLimit(3)
            Text(avFmtBytes(size(file))).foregroundStyle(.secondary)
        }.swipeActions { Button("Delete", role: .destructive) { pending = file } }
    }
    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(dl.freeBytes >= 0 ? avFmtBytes(dl.freeBytes) + " free" : "On My iPhone").font(.title.bold())
            Text("Avenger downloads · \(avFmtBytes(bytes(.all)))").font(.caption)
            let total = max(1,bytes(.all))
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(AvCategory.allCases.filter { $0 != .all }) { category in
                        Rectangle().fill(color(category)).frame(width: geo.size.width * CGFloat(bytes(category)) / CGFloat(total))
                    }
                }
            }.frame(height: 14).background(.secondary.opacity(0.15)).clipShape(Capsule())
        }.padding(.vertical,8)
    }
    private func color(_ category: AvCategory) -> Color {
        switch category { case .video: return .indigo; case .image: return .teal; case .document: return .orange; default: return .pink }
    }
    var body: some View {
        List {
            summary
            Section("Avenger files") {
                ForEach(AvCategory.allCases.filter { $0 != .all }) { category in
                    HStack {
                        Label(category.rawValue, systemImage: category.icon).foregroundColor(color(category))
                        Spacer()
                        Text(avFmtBytes(bytes(category)))
                    }
                }
                if scanning { ProgressView("Checking sizes and duplicates") }
                else { Button("Refresh storage", action: scan) }
            }
            Section("Browser data") {
                LabeledContent("WebKit cache on disk", value: webCache.map { avFmtBytes($0) } ?? "Unavailable")
                Text("Includes only files visible inside this app’s cache folder.").font(.caption).foregroundStyle(.secondary)
                NavigationLink("Manage Data by Website") { AvSiteStorage() }
                LabeledContent("Sites with cached data", value: String(cache))
                LabeledContent("Cookies", value: String(cookies))
                LabeledContent("History", value: String(vm.history.count))
                NavigationLink("Review and clear data") { AvPrivacySettings(vm: vm) }
                Button("Clean old temporary files (\(stale.count))", role: .destructive) { clear = true }.disabled(stale.isEmpty || dl.activeCount > 0)
                if !notice.isEmpty { Text(notice) }
            }
            Section("Duplicate copies") {
                if duplicate.isEmpty && !scanning { Text("No duplicate copies found") }
                ForEach(files.filter { duplicate.contains($0.id) }) { file in row(file) }
            }
            Section("Largest downloads") {
                if files.isEmpty { Text("No completed downloads") }
                ForEach(files.prefix(20)) { file in row(file) }
            }
        }.onAppear(perform: scan)
        .confirmationDialog("Remove temporary files older than a week?", isPresented: $clear, titleVisibility: .visible) {
            Button("Clean up", role: .destructive) {
                guard dl.activeCount == 0 else { return }
                var count = 0
                for url in stale where url.deletingLastPathComponent().standardizedFileURL.path == dl.partDir.standardizedFileURL.path && url.pathExtension == "tmp" {
                    if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                       modified.timeIntervalSinceNow < -604800 {
                        do { try FileManager.default.removeItem(at: url); count += 1 } catch { continue }
                    }
                }
                notice = "\(count) temporary files removed"
                scan()
            }
        }
        .confirmationDialog("Delete downloaded file?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending) { file in
            Button("Delete", role: .destructive) {
                if dl.items.contains(file) { dl.delete(file); scan() }
            }
        } message: { file in Text(file.localFileName) }
    }
}


private struct AvScreenshotPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var shot: AvScreenshotResult
    @State private var exportItem: AvExportURL?
    @State private var shareItem: AvExportURL?
    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: shot.savedToPhotos ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundColor(shot.savedToPhotos ? .green : .orange)
                    Text(shot.statusText).font(.subheadline.bold())
                    Spacer()
                    if !shot.savedToPhotos {
                        Button(shot.temporary ? "Save to Photos" : "Retry") { AvPhotoSaver.save(fileURL: shot.fileURL, fallback: shot.image) { ok, msg in shot.savedToPhotos = ok; shot.statusText = msg } }.buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }.padding(.horizontal)
                ScrollView {
                    Image(uiImage: shot.image).resizable().scaledToFit().cornerRadius(12).shadow(radius: 6).padding(.horizontal)
                }
                HStack(spacing: 12) {
                    Button { exportItem = AvExportURL(url: shot.fileURL) } label: { Label("Save to Files", systemImage: "folder.badge.plus").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                    Button { shareItem = AvExportURL(url: shot.fileURL) } label: { Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                }.padding(.horizontal).padding(.bottom, 12)
            }
            .navigationTitle("Full Webpage Screenshot").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $exportItem) { AvExportPicker(url: $0.url) }
            .sheet(item: $shareItem) { AvShareSheet(items: [$0.url]) }
            .onDisappear { if shot.temporary && exportItem == nil && shareItem == nil { try? FileManager.default.removeItem(at: shot.fileURL) } }
        }
    }
}

private struct AvVideoPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var tab: AvTab
    @ObservedObject var dl: AvDownloadManager
    var onOpenDownloads: () -> Void
    @State private var confirming: AvDetectedVideo?
    @State private var mainOpts: [AvDetectedVideo] = []
    @State private var otherOpts: [AvDetectedVideo] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { Task { await reload() } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.clockwise.circle.fill").font(.title2).foregroundColor(.orange)
                            VStack(alignment: .leading) { Text("Refresh Video List (Skip Ad)").font(.subheadline.bold()).foregroundColor(.primary); Text("Tap after any ad finishes to capture the real video").font(.caption).foregroundColor(.secondary) }
                            Spacer(); if loading { ProgressView() }
                        }
                    }
                }
                if loading { HStack { ProgressView(); Text("Checking duration & qualities...").font(.subheadline).foregroundColor(.secondary) } }
                else if mainOpts.isEmpty && otherOpts.isEmpty { Text("Play the video for 2 seconds, then tap Refresh above.").font(.subheadline).foregroundColor(.secondary) }
                else {
                    if !mainOpts.isEmpty { Section("Main Video — Available Resolutions") { ForEach(mainOpts) { row($0) } } }
                    if !otherOpts.isEmpty { Section("Other / Short Clips (Possible Ads)") { ForEach(otherOpts) { row($0) } } }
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
            .sheet(item: $confirming) { chosen in
                let variants = [chosen] + mainOpts.filter {
                    $0.sourceGroup == chosen.sourceGroup && $0.format == chosen.format &&
                    ($0.url != chosen.url || $0.targetCompressHeight != chosen.targetCompressHeight)
                }
                AvNewTransfer(dl: dl, videos: variants, origin: tab.webView, started: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onOpenDownloads() }
                    }
                })
            }
            .refreshable { await reload() }.task { await fetch() }
        }
    }
    private func row(_ o: AvDetectedVideo) -> some View {
        Button { confirming = o } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundColor(o.isLikelyAd ? .orange : (o.targetCompressHeight != nil ? .green : .blue))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(o.qualityLabel).font(.headline).foregroundColor(.primary)
                        if o.isActiveMatch { badge("Playing", .purple) }
                        if o.targetCompressHeight != nil { badge("Compressed", .green) }
                        if o.isLikelyAd { badge("Ad / Short", .orange) }
                    }
                    HStack(spacing: 8) {
                        Text(o.format).font(.caption.bold()).foregroundColor(.blue)
                        let du = avFmtDur(o.durationSeconds); if !du.isEmpty { Text(du).font(.caption.bold()).foregroundColor(.green) }
                        if let b = o.estimatedBytes, b > 0 { Text(o.targetCompressHeight != nil ? "~\(avFmtBytes(b))" : avFmtBytes(b)).font(.caption).foregroundColor(.secondary) }
                    }
                }; Spacer()
            }
        }
    }
    private func badge(_ t: String, _ c: Color) -> some View {
        Text(t).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(c.opacity(0.22))).foregroundColor(c)
    }
    private func fetch() async {
        loading = true
        let r = await dl.resolveOptions(from: tab.detectedVideos, activeSrc: tab.activeVideoSrc, activeDur: tab.activeVideoDuration, activeH: tab.activeVideoHeight, webView: tab.webView)
        mainOpts = r.main; otherOpts = r.others; loading = false
    }
    private func reload() async { loading = true; await MainActor.run { tab.refreshVideos() }; try? await Task.sleep(nanoseconds: 750_000_000); await fetch() }
}

private struct AvDownloadsSheet: View {
    var palette = AvPalette()
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var dl: AvDownloadManager
    var onOpenSource: (String) -> Void
    var onToast: (String) -> Void
    @State private var filter: AvCategory = .all
    @State private var expItem: AvExportURL?
    @State private var playItem: AvExportURL?
    @State private var qlItem: AvExportURL?
    @State private var shareItem: AvExportURL?

    @State private var query = ""
    @State private var scope = "All"
    @State private var order = "Newest"
    @State private var adding = false
    @State private var removing: [AvDownloadItem] = []
    @State private var selectedFiles = Set<UUID>()
    @State private var selectingFiles = false
    @State private var selectedURLs: [URL] = []
    @State private var sharingBatch = false

    private var shown: [AvDownloadItem] {
        let result = dl.items.filter { item in
            guard filter == .all || item.category == filter else { return false }
            guard query.isEmpty || item.title.localizedCaseInsensitiveContains(query) || item.localFileName.localizedCaseInsensitiveContains(query) else { return false }
            switch scope {
            case "Finished": return item.status == .completed
            case "Failed": return [.failed, .cancelled].contains(item.status)
            case "Active": return ![.completed, .failed, .cancelled].contains(item.status)
            default: return true
            }
        }
        return result.sorted {
            switch order {
            case "Name": return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            case "Size": return $0.totalBytes > $1.totalBytes
            default: return $0.createdAt > $1.createdAt
            }
        }
    }

    private var tools: some View {
        Menu {
            Picker("Category", selection: $filter) {
                ForEach(AvCategory.allCases) { cat in Label(cat.rawValue, systemImage: cat.icon).tag(cat) }
            }
            Picker("Sort by", selection: $order) {
                ForEach(["Newest","Name","Size"], id: \.self) { Text($0) }
            }
            Section("App-managed transfers") {
                Toggle("Wi-Fi only", isOn: $dl.wifiOnly)
                Picker("Simultaneous downloads", selection: $dl.limit) {
                    ForEach(1...6, id: \.self) { Text(String($0)).tag($0) }
                }
            }
            Button("Rescan downloaded files") { dl.rescan() }
            Button(selectingFiles ? "End Selection" : "Select Downloads") { selectedFiles.removeAll(); selectingFiles.toggle() }
            Section("Matching downloads") {
                Button("Pause all") {
                    for item in shown where [.queued,.downloading,.waitingForNetwork].contains(item.status) && item.engine != .localBlob { dl.pause(item.id) }
                }
                Button("Resume all") {
                    for item in shown where [.paused,.failed].contains(item.status) { dl.resume(item.id) }
                }
                Button("Delete matching files", role: .destructive) { removing = shown }.disabled(shown.isEmpty)
            }
        } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Download options") }
    }

    var body: some View {
        NavigationStack {
            List {
                AvTransferStats(items: dl.items)
                Picker("Status", selection: $scope) {
                    ForEach(["All","Active","Finished","Failed"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                if filter != .all { Button("Clear filter · " + filter.rawValue) { filter = .all } }
                if dl.wifiOnly { Label("Wi-Fi only for app-managed transfers. WebKit downloads use system settings.", systemImage: "wifi").font(.caption) }
                if !dl.isOnline { Label("Offline · waiting for network", systemImage: "wifi.slash") }
                if selectingFiles {
                    let batch = shown.filter { selectedFiles.contains($0.id) }
                    Button("Select All Matching") { selectedFiles = Set(shown.map(\.id)) }
                    Button("Pause Selected") { for item in batch where item.managed && [.queued,.downloading].contains(item.status) { dl.pause(item.id) } }
                    Button("Resume Selected") { for item in batch where [.paused,.failed].contains(item.status) { dl.resume(item.id) } }
                    Button("Share Completed") {
                        let urls = batch.filter { $0.status == .completed }.map { dl.fileURL(for: $0) }
                        if !urls.isEmpty { selectedURLs = urls; sharingBatch = true }
                    }
                    Button("Delete Selected (\(batch.count))", role: .destructive) { removing = batch }.disabled(batch.isEmpty)
                    Button("End Selection") { selectedFiles.removeAll(); selectingFiles = false }
                }
                if shown.isEmpty { Text("No matching downloads").foregroundColor(.secondary) }
                ForEach(shown) { item in
                    if selectingFiles {
                        Button {
                            if !selectedFiles.insert(item.id).inserted { selectedFiles.remove(item.id) }
                        } label: {
                            Label(item.localFileName.isEmpty ? item.title : item.localFileName, systemImage: selectedFiles.contains(item.id) ? "checkmark.circle.fill" : "circle")
                        }
                    } else { itemRow(item)
                        .padding(.vertical, 6)
                        .listRowSeparator(.hidden)
                        .listRowBackground(RoundedRectangle(cornerRadius: 18).fill(Color(uiColor: .secondarySystemGroupedBackground)).padding(.vertical, 3))
                        .swipeActions {
                        Button(role: .destructive) { removing = [item] } label: { Label("Delete", systemImage: "trash") } }
                    }
                }
            }
            .navigationTitle("Downloads").searchable(text: $query, prompt: "Search downloads")
            .sheet(isPresented: $sharingBatch) { AvShareSheet(items: selectedURLs.map { $0 as Any }) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { adding = true } label: { Image(systemName: "plus").accessibilityLabel("New download") }
                    tools
                }
            }
            .tint(palette.accent)
            .confirmationDialog("Delete \(removing.count) downloads and their files?", isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } }), titleVisibility: .visible, presenting: removing) { files in
                Button("Delete", role: .destructive) { for file in files { dl.delete(file) } }
                Button("Cancel", role: .cancel) {}
            }
            .safeAreaInset(edge: .bottom) {
                if dl.extracting { ProgressView("Extracting ZIP...").padding().background(.regularMaterial, in: Capsule()) }
                else if let message = dl.extractionMessage {
                    Button { dl.extractionMessage = nil } label: { Text(message).font(.footnote).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) }
                }
            }
            .sheet(isPresented: $adding) { AvNewTransfer(dl: dl) }
            .sheet(item: $expItem) { AvExportPicker(url: $0.url) }
            .fullScreenCover(item: $playItem) { AvPlayerRouterSheet(url: $0.url, playlist: dl.videoPlaylist) }
            .sheet(item: $qlItem) { AvQuickLookSheet(url: $0.url) }
            .sheet(item: $shareItem) { AvShareSheet(items: [$0.url]) }
        }
    }
    private func itemRow(_ item: AvDownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                if item.category == .video && item.status == .completed {
                    AvVideoThumb(url: dl.fileURL(for: item))
                } else { Image(systemName: item.category.icon).font(.title3).foregroundColor(.teal).frame(width: 28) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.headline).lineLimit(3).truncationMode(.middle)
                    if item.totalBytes > 0 { Text(avFmtBytes(item.totalBytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    Text("\(item.qualityLabel) • \(item.createdAt.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundColor(.secondary)
                }
                Spacer(); statusBadge(item)
            }
            if [.downloading,.merging,.converting].contains(item.status) {
                ProgressView(value: item.progress).tint(item.status == .converting ? .green : .blue)
                HStack {
                    Text(avFmtSizeLine(item)).font(.caption2.monospacedDigit()).foregroundColor(.secondary).lineLimit(1)
                    Spacer()
                    if item.status == .downloading {
                        Text(avFmtSpeedLine(item) + item.eta).font(.caption2.bold().monospacedDigit()).foregroundColor(.blue)
                    }
                }
                if let note = item.statusNote, !note.isEmpty {
                    Text(note).font(.caption2).foregroundColor(.orange).lineLimit(1)
                }
                if item.status == .downloading {
                    HStack(spacing: 10) {
                        Button { dl.pause(item.id) } label: { Label("Pause", systemImage: "pause.fill").font(.caption.bold()) }.buttonStyle(.bordered)
                        Button(role: .destructive) { dl.cancel(item.id) } label: { Label("Cancel", systemImage: "xmark").font(.caption.bold()) }.buttonStyle(.bordered)
                    }
                }
            } else if item.status == .queued {
                HStack {
                    Button("Move to front") { dl.prioritize(item.id) }
                    Button("Pause") { dl.pause(item.id) }
                }.buttonStyle(.bordered)
            } else if [.paused,.waitingForNetwork,.failed,.cancelled].contains(item.status) {
                if item.progress > 0 { ProgressView(value: item.progress).tint(.orange) }
                if let n = item.statusNote { Text(n).font(.caption).foregroundColor(.orange) }
                if let e = item.errorMessage { Text(e).font(.caption2).foregroundColor(.red) }
                HStack(spacing: 10) {
                    Button { dl.resume(item.id) } label: { Label("Resume", systemImage: "play.fill").font(.caption.bold()) }.buttonStyle(.borderedProminent)
                    if !item.refererURL.isEmpty { Button { dismiss(); onOpenSource(item.refererURL) } label: { Label("Refresh", systemImage: "arrow.clockwise").font(.caption.bold()) }.buttonStyle(.bordered) }
                    Spacer(); if item.downloadedBytes > 0 { Text("\(avFmtBytes(item.downloadedBytes)) saved").font(.caption2).foregroundColor(.secondary) }
                }
            } else if item.status == .completed {
                let url = dl.fileURL(for: item)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if item.detectedType == "zip" {
                            Button { dl.extract(item) } label: { Label("Extract ZIP", systemImage: "archivebox").font(.caption.bold()) }
                                .buttonStyle(.borderedProminent).disabled(dl.extracting)
                        } else if item.category == .video {
                            Button { playItem = AvExportURL(url: url) } label: { Label("Play", systemImage: "play.fill").font(.caption.bold()) }.buttonStyle(.borderedProminent)
                        } else {
                            Button { qlItem = AvExportURL(url: url) } label: { Label("Preview", systemImage: "eye.fill").font(.caption.bold()) }.buttonStyle(.borderedProminent)
                        }
                        if item.detectedType != "zip" && (item.category == .software || item.category == .video) {
                            Button { playItem = AvExportURL(url: url) } label: { Label("Open with VLC", systemImage: "play.circle").font(.caption.bold()) }.buttonStyle(.bordered)
                        }
                        if item.category == .image {
                            Button { AvPhotoSaver.save(fileURL: url) { _, m in onToast(m) } } label: { Label("Save to Photos", systemImage: "photo.badge.plus").font(.caption.bold()) }.buttonStyle(.bordered)
                        }
                        Button { expItem = AvExportURL(url: url) } label: { Label("Files", systemImage: "folder.badge.plus").font(.caption.bold()) }.buttonStyle(.bordered)
                        Button { shareItem = AvExportURL(url: url) } label: { Label("Share", systemImage: "square.and.arrow.up").font(.caption.bold()) }.buttonStyle(.bordered)
                        
                    }
                }
            }
        }.padding(.vertical, 6)
    }
    @ViewBuilder private func statusBadge(_ item: AvDownloadItem) -> some View {
        switch item.status {
        case .queued: Text("Queued").font(.caption.bold()).foregroundColor(.teal)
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

private struct AvAddFavSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var title: String
    @State var url: String
    var onSave: (String, String) -> Void
    private var validAddress: String? { AvPolicy.favorite(url) }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (e.g. GitHub)", text: $title)
                TextField("Website URL (e.g. github.com)", text: $url).keyboardType(.URL).autocapitalization(.none).autocorrectionDisabled()
                if !url.isEmpty && validAddress == nil {
                    Text("Enter a valid website address without a username or password.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add Favorite").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { if let validAddress { onSave(title, validAddress); dismiss() } }.disabled(validAddress == nil) }
            }
        }
    }
}

// MARK: - Start Page & Tab Switcher

private func avHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
    guard UserDefaults.standard.object(forKey: "av.design.haptics") as? Bool ?? true else { return }
    UIImpactFeedbackGenerator(style: style).impactOccurred()
}

private struct AvTabFramesKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct AvClosedTabSnapshot: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let url: String
    let isPrivate: Bool
    var isStartPage: Bool = false
}

private func avSingleCardSize(safeSize: CGSize, fullSize: CGSize) -> CGSize {
    let ratio = max(0.35, fullSize.width / max(1, fullSize.height))
    let headerH: CGFloat = 64
    let footerH: CGFloat = 76
    let labelAndGaps: CGFloat = 76
    let maxH = max(240, safeSize.height - headerH - footerH - labelAndGaps)
    let maxW = max(160, safeSize.width - 96)
    let wFromH = maxH * ratio
    if wFromH <= maxW {
        return CGSize(width: wFromH, height: maxH)
    }
    return CGSize(width: maxW, height: maxW / ratio)
}

@MainActor
private func avRenderStartPageSnapshot(
    vm: AvBrowserStore,
    dlCount: Int,
    fullSize: CGSize,
    topInset: CGFloat
) -> UIImage? {
    let view = AvStartPageSnapshotView(
        fullSize: fullSize,
        topInset: topInset,
        isPrivate: vm.isPrivate,
        showAllFavs: vm.showAllFavs,
        favorites: vm.favorites,
        section: vm.startSection,
        readingCount: vm.readingList.count,
        historyCount: vm.history.count,
        downloadsCount: dlCount
    )
    let renderer = ImageRenderer(content: view)
    renderer.scale = min(1, 240 / max(1, fullSize.width))
    return renderer.uiImage
}

private struct AvTabPreviewSurface: View {
    let isStartPage: Bool
    let isPrivate: Bool
    let displayHost: String
    let snapshot: UIImage?
    let fullSize: CGSize
    let topInset: CGFloat
    let vm: AvBrowserStore
    let dlCount: Int

    var body: some View {
        Group {
            if let s = snapshot {
                Image(uiImage: s)
                    .resizable()
                    .scaledToFill()
            } else if isStartPage {
                AvStartPageSnapshotView(
                    fullSize: fullSize,
                    topInset: topInset,
                    isPrivate: isPrivate,
                    showAllFavs: vm.showAllFavs,
                    favorites: vm.favorites,
                    section: vm.startSection,
                    readingCount: vm.readingList.count,
                    historyCount: vm.history.count,
                    downloadsCount: dlCount
                )
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(avHex: "#202733"), Color(avHex: "#151922")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: 8) {
                        Image(systemName: "globe")
                            .font(.system(size: 32, weight: .light))
                            .foregroundColor(.white.opacity(0.65))
                        if !displayHost.isEmpty {
                            Text(displayHost)
                                .font(.caption.bold())
                                .foregroundColor(.white.opacity(0.84))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(.white.opacity(0.14)))
                                .lineLimit(1)
                        }
                    }
                    .padding()
                }
            }
        }
    }
}

private struct AvMorphContainer<Content: View>: View, Animatable {
    var progress: CGFloat
    let fromRect: CGRect
    let toRect: CGRect
    let toCorner: CGFloat
    let fullSize: CGSize
    let content: () -> Content

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let t = max(0, min(1, progress))
        let visW = fromRect.width + (toRect.width - fromRect.width) * t
        let visH = fromRect.height + (toRect.height - fromRect.height) * t
        let cx = fromRect.midX + (toRect.midX - fromRect.midX) * t
        let cy = fromRect.midY + (toRect.midY - fromRect.midY) * t
        let corner = toCorner * t
        let scale = max(0.01, visW / max(1, fullSize.width))
        let unscaledH = min(fullSize.height, visH / scale)

        content()
            .frame(width: fullSize.width, height: fullSize.height, alignment: .top)
            .frame(width: fullSize.width, height: unscaledH, alignment: .top)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: corner / scale, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner / scale, style: .continuous)
                    .strokeBorder(.white.opacity(0.24 * Double(t)), lineWidth: 0.7 / scale)
            )
            .scaleEffect(scale)
            .shadow(color: .black.opacity(0.38 * Double(t)), radius: 22 * t, y: 10 * t)
            .position(x: cx, y: cy)
            .allowsHitTesting(false)
    }
}

private struct AvTabMorphCard: View {
    let tab: AvTab
    let snapshot: UIImage?
    let vm: AvBrowserStore
    let dlCount: Int
    let progress: CGFloat
    let fromRect: CGRect
    let toRect: CGRect
    let toCorner: CGFloat
    let fullSize: CGSize
    let topInset: CGFloat

    var body: some View {
        AvMorphContainer(
            progress: progress,
            fromRect: fromRect,
            toRect: toRect,
            toCorner: toCorner,
            fullSize: fullSize
        ) {
            ZStack(alignment: .top) {
                if tab.isStartPage {
                    AvStartPageSnapshotView(
                        fullSize: fullSize,
                        topInset: topInset,
                        isPrivate: tab.isPrivate,
                        showAllFavs: vm.showAllFavs,
                        favorites: vm.favorites,
                        section: vm.startSection,
                        readingCount: vm.readingList.count,
                        historyCount: vm.history.count,
                        downloadsCount: dlCount
                    )
                    if let s = snapshot {
                        Image(uiImage: s)
                            .resizable()
                            .scaledToFill()
                            .frame(width: fullSize.width, height: fullSize.height, alignment: .top)
                            .clipped()
                    }
                } else if let s = snapshot {
                    Color(avHex: "#151922")
                    Image(uiImage: s)
                        .resizable()
                        .scaledToFill()
                        .frame(width: fullSize.width, height: max(1, fullSize.height - topInset), alignment: .top)
                        .clipped()
                        .padding(.top, topInset)
                } else {
                    AvTabPreviewSurface(
                        isStartPage: false,
                        isPrivate: tab.isPrivate,
                        displayHost: tab.displayHost,
                        snapshot: nil,
                        fullSize: fullSize,
                        topInset: topInset,
                        vm: vm,
                        dlCount: dlCount
                    )
                }
            }
        }
    }
}

private struct AvTabSwitcher: View {
    @ObservedObject var vm: AvBrowserStore
    let dlCount: Int
    let safeSize: CGSize
    let fullSize: CGSize
    let topInset: CGFloat
    var switcherVisible: Bool
    var hiddenCardID: UUID?
    var onSelectTab: (AvTab) -> Void
    var onNewTab: () -> Void
    var onDuplicateTab: (AvTab) -> Void
    var onReopenClosed: (AvClosedTabSnapshot) -> Void
    var onDone: () -> Void
    var onDownloads: () -> Void
    var onSettings: () -> Void

    @Namespace private var segNS
    @State private var searching = false
    @State private var q = ""
    @State private var dragOffsets: [UUID: CGFloat] = [:]
    @State private var undoInfo: AvClosedTabSnapshot?
    @State private var undoWork: DispatchWorkItem?

    @State private var groupFilter = ""
    @State private var chosen = Set<UUID>()
    @State private var grouping = false
    @State private var groupName = ""
    @State private var selecting = false
    @State private var confirmClose = false
    private var groups: [String] { Set(vm.currentTabs.map(\.group).filter { !$0.isEmpty }).sorted() }
    private var tabs: [AvTab] {
        let results = vm.currentTabs.filter {
            (groupFilter.isEmpty || $0.group == groupFilter) &&
            (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) || $0.urlString.localizedCaseInsensitiveContains(q))
        }
        return results.filter(\.pinned) + results.filter { !$0.pinned }
    }
    private var organization: some View {
        HStack {
            Menu {
                Button("All tabs") { groupFilter = "" }
                ForEach(groups, id: \.self) { name in Button(name) { groupFilter = name } }
            } label: { Label(groupFilter.isEmpty ? "All tabs" : groupFilter, systemImage: "folder") }
            Spacer()
            if selecting {
                Menu("Actions (\(chosen.count))") {
                    Button("Name Group") { groupName = ""; grouping = true }
                    ForEach(groups, id: \.self) { name in Button(name) { vm.organize(chosen, group: name); chosen.removeAll() } }
                    Button("Ungroup") { vm.organize(chosen, group: ""); groupFilter = "" }
                    Button("Pin") { vm.organize(chosen, pin: true) }
                    Button("Unpin") { vm.organize(chosen, pin: false) }
                    Button("Close Selected", role: .destructive) { confirmClose = true }
                }.disabled(chosen.isEmpty)
            }
            Button(selecting ? "Done" : "Edit") { chosen.removeAll(); selecting.toggle() }
        }.font(.subheadline.bold()).foregroundColor(.white).padding(.horizontal, 20)
        .alert("Tab group", isPresented: $grouping) {
            TextField("Group name", text: $groupName)
            Button("Save") { vm.organize(chosen, group: groupName); groupFilter = ""; chosen.removeAll() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Close selected tabs?", isPresented: $confirmClose) {
            Button("Close Selected", role: .destructive) {
                let closing = vm.currentTabs.filter { chosen.contains($0.id) }
                chosen.removeAll(); selecting = false; groupFilter = ""
                for tab in closing { vm.close(tab) }
            }
        }
        .onChange(of: vm.isPrivate) { _ in chosen.removeAll(); q = ""; groupFilter = ""; selecting = false }
    }
    private func organizedCard(_ t: AvTab, size: CGSize?) -> some View {
        tabCard(t, singleSize: size)
            .overlay(alignment: .bottomLeading) {
                if t.pinned || !t.group.isEmpty {
                    Label(t.group.isEmpty ? "Pinned" : t.group, systemImage: t.pinned ? "pin.fill" : "folder")
                        .font(.caption.bold()).lineLimit(1).padding(6).background(.thinMaterial, in: Capsule()).padding(6).allowsHitTesting(false)
                }
            }
            .draggable(t.id.uuidString)
            .dropDestination(for: String.self) { ids, _ in vm.reorder(ids.first, to: t) }
            .overlay {
                if selecting {
                    Button {
                        if !chosen.insert(t.id).inserted { chosen.remove(t.id) }
                    } label: {
                        Image(systemName: chosen.contains(t.id) ? "checkmark.circle.fill" : "circle").font(.largeTitle)
                            .foregroundColor(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.opacity(0.36))
                    }.buttonStyle(.plain)
                }
            }
    }

    private var normalLabel: String {
        if vm.normalTabs.count == 1 && vm.normalTabs[0].isStartPage {
            return "Start Page"
        }
        return vm.normalTabs.count == 1 ? "1 Tab" : "\(vm.normalTabs.count) Tabs"
    }

    var body: some View {
        ZStack {
            // Safari-style blurred live wallpaper backdrop
            ZStack {
                AvWallpaper(priv: vm.isPrivate)
                    .drawingGroup()
                    .blur(radius: 30, opaque: true)
                Color.black.opacity(vm.isPrivate ? 0.36 : 0.24)
            }
            .ignoresSafeArea()
            .opacity(switcherVisible ? 1 : 0)

            VStack(spacing: 0) {
                // Clean Safari header (empty center)
                HStack(spacing: 12) {
                    if searching {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundColor(.white.opacity(0.75))
                            TextField("Search Tabs", text: $q).foregroundColor(.white)
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    q = ""
                                    searching = false
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.7))
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .avCapsule()
                    } else {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { searching = true }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 46, height: 46)
                                .avCircle()
                        }
                        Spacer()
                    }

                    Menu {
                        Button { onNewTab() } label: { Label("New Tab", systemImage: "plus") }
                        Button { onDownloads() } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                        Button { onSettings() } label: { Label("Settings", systemImage: "gearshape") }
                        Divider()
                        Toggle(isOn: $vm.adBlocker) { Label("Ad Blocker", systemImage: "shield.lefthalf.filled") }
                AvPopupPicker(vm: vm)
                        Toggle(isOn: $vm.isMobileMode) { Label("Mobile Mode", systemImage: "iphone") }
                        Toggle(isOn: $vm.adaptiveDark) { Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled") }
                        Divider()
                        Button(role: .destructive) {
                            avHaptic(.medium)
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) { vm.closeAll() }
                        } label: { Label("Close All Tabs", systemImage: "xmark.square") }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 46, height: 46)
                            .avCircle()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .opacity(switcherVisible ? 1 : 0)
                .offset(y: switcherVisible ? 0 : -12)

                organization
                if tabs.isEmpty { Text("No matching tabs").foregroundColor(.white) }
                // Tab Area
                if tabs.count == 1, let singleTab = tabs.first {
                    let cardSz = avSingleCardSize(safeSize: safeSize, fullSize: fullSize)
                    Spacer(minLength: 10)
                    organizedCard(singleTab, size: cardSz)
                        .frame(width: cardSz.width)
                    Spacer(minLength: 12)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            LazyVGrid(
                                columns: [
                                    GridItem(.flexible(), spacing: 16),
                                    GridItem(.flexible(), spacing: 16)
                                ],
                                spacing: 22
                            ) {
                                ForEach(tabs) { organizedCard($0, size: nil) }
                            }
                            .padding(.top, 18)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 24)
                            .id(vm.isPrivate)
                            .transition(
                                .asymmetric(
                                    insertion: .move(edge: vm.isPrivate ? .trailing : .leading).combined(with: .opacity),
                                    removal: .move(edge: vm.isPrivate ? .leading : .trailing).combined(with: .opacity)
                                )
                            )
                        }
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.04),
                                    .init(color: .black, location: 0.94),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .onAppear { proxy.scrollTo(vm.activeTab.id, anchor: .center) }
                    }
                }

                // Undo Closed Tab Toast
                if !vm.isPrivate, let info = undoInfo {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.caption.bold())
                            .foregroundColor(.cyan)
                        Text("Closed \"\(info.title)\"")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Undo") {
                            avHaptic(.light)
                            undoWork?.cancel()
                            undoInfo = nil
                            onReopenClosed(info)
                        }
                        .font(.caption.bold())
                        .foregroundColor(.cyan)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .avCapsule(true)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // Bottom Controls
                HStack(spacing: 12) {
                    Button {
                        avHaptic(.light)
                        onNewTab()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 50, height: 50)
                            .avCircle()
                    }
                    .contextMenu {
                        Button { onNewTab() } label: { Label("New Tab", systemImage: "plus") }
                        if !vm.isPrivate && !vm.recentlyClosed.isEmpty {
                            Section("Recently Closed Tabs") {
                                ForEach(vm.recentlyClosed.prefix(6)) { closed in
                                    Button { onReopenClosed(closed) } label: {
                                        Label(closed.title, systemImage: "clock.arrow.circlepath")
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 0) {
                        Button {
                            avHaptic(.light)
                            let enter = { AvLock.shared.privateVisible = true; vm.isPrivate = true }
                            if AvLock.shared.protectPrivate { AvLock.shared.authorize("Open private tabs", then: enter) }
                            else { enter() }
                        } label: {
                            Text("Private")
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundColor(vm.isPrivate ? .white : .white.opacity(0.62))
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background {
                                    if vm.isPrivate {
                                        Capsule()
                                            .fill(Color.white.opacity(0.24))
                                            .matchedGeometryEffect(id: "avSegPill", in: segNS)
                                    }
                                }
                        }
                        Button {
                            avHaptic(.light)
                            AvLock.shared.privateVisible = false
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { vm.isPrivate = false }
                        } label: {
                            Text(normalLabel)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundColor(!vm.isPrivate ? .white : .white.opacity(0.62))
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background {
                                    if !vm.isPrivate {
                                        Capsule()
                                            .fill(Color.white.opacity(0.24))
                                            .matchedGeometryEffect(id: "avSegPill", in: segNS)
                                    }
                                }
                        }
                    }
                    .padding(4)
                    .avCapsule(true)

                    Button {
                        avHaptic(.light)
                        onDone()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 50, height: 50)
                            .background(Circle().fill(Color(avHex: vm.isPrivate ? "#7C5CFF" : "#34A9FF")))
                            .shadow(color: Color.black.opacity(0.28), radius: 8, y: 3)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
                .opacity(switcherVisible ? 1 : 0)
                .offset(y: switcherVisible ? 0 : 18)
            }
        }
    }

    private func tabCard(_ t: AvTab, singleSize: CGSize?) -> some View {
        let isSingle = (singleSize != nil)
        let cardW: CGFloat = singleSize?.width ?? max(120, (safeSize.width - 52) / 2)
        let cardH: CGFloat = singleSize?.height ?? 248
        let cornerR: CGFloat = isSingle ? 28 : 22
        let isActive = (t.id == vm.activeTab.id)
        let isHidden = (hiddenCardID == t.id)
        let dx = dragOffsets[t.id] ?? 0

        return VStack(spacing: isSingle ? 12 : 9) {
            ZStack(alignment: .topTrailing) {
                AvTabPreviewSurface(
                    isStartPage: t.isStartPage,
                    isPrivate: t.isPrivate,
                    displayHost: t.displayHost,
                    snapshot: t.snapshot,
                    fullSize: fullSize,
                    topInset: topInset,
                    vm: vm,
                    dlCount: dlCount
                )
                .frame(width: cardW, height: cardH, alignment: .top)
                .clipped()
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: AvTabFramesKey.self,
                            value: [t.id: proxy.frame(in: .named("avRoot"))]
                        )
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerR, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerR, style: .continuous)
                        .strokeBorder(
                            .white.opacity((!isSingle && isActive) ? 0.55 : 0.20),
                            lineWidth: (!isSingle && isActive) ? 1.4 : 0.8
                        )
                )
                .shadow(color: .black.opacity(isSingle ? 0.36 : 0.28), radius: isSingle ? 20 : 10, y: isSingle ? 10 : 5)

                // Hide '×' on single tab to match Safari cleanly
                if !isSingle {
                    Button { closeCard(t) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(.black.opacity(0.60)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.32), lineWidth: 0.7))
                    }
                    .padding(9)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerR, style: .continuous))
            .onTapGesture {
                avHaptic(.light)
                onSelectTab(t)
            }
            .contextMenu {
                Button(t.pinned ? "Unpin" : "Pin") { vm.organize([t.id], pin: !t.pinned) }
                    Button { vm.moveToFront(t) } label: { Label("Move to Front", systemImage: "arrow.up.to.line") }
                    Button { onDuplicateTab(t) } label: { Label("Duplicate Tab", systemImage: "plus.square.on.square") }
                if !t.isStartPage && !t.urlString.isEmpty {
                    Button {
                        UIPasteboard.general.string = t.urlString
                        vm.showToast("Link copied")
                    } label: { Label("Copy Link", systemImage: "doc.on.doc") }
                    if let u = URL(string: t.urlString) {
                        Button { UIApplication.shared.open(u) } label: { Label("Open in Safari", systemImage: "safari") }
                    }
                }
                if vm.currentTabs.count > 1 {
                    Button {
                        avHaptic(.medium)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { vm.closeOthers(keeping: t) }
                    } label: { Label("Close Other Tabs", systemImage: "xmark.square") }
                }
                if !t.isStartPage || vm.currentTabs.count > 1 {
                    Button(role: .destructive) { closeCard(t) } label: { Label("Close Tab", systemImage: "trash") }
                }
            }

            // Safari-style label sitting BELOW the card
            HStack(spacing: 6) {
                Image(systemName: t.isStartPage ? "square.grid.3x3.fill" : "globe")
                    .font(.system(size: isSingle ? 13 : 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                Text(t.isStartPage ? "Start Page" : (t.title.isEmpty ? t.displayHost : t.title))
                    .font(.system(size: isSingle ? 15 : 13, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }
            .opacity(switcherVisible ? 1 : 0)
        }
        .id(t.id)
        .opacity(isHidden ? 0 : (switcherVisible ? max(0.22, 1.0 - Double(abs(dx) / 280.0)) : 0))
        .scaleEffect(isHidden ? 1.0 : (switcherVisible ? 1.0 : 0.94))
        .offset(x: dx)
        .rotationEffect(.degrees(Double(dx / 26)))
        .simultaneousGesture(
            DragGesture(minimumDistance: 18, coordinateSpace: .local)
                .onChanged { val in
                    guard !isSingle || !t.isStartPage else { return }
                    guard abs(val.translation.width) > abs(val.translation.height) * 1.3 else { return }
                    dragOffsets[t.id] = val.translation.width
                }
                .onEnded { val in
                    guard let current = dragOffsets[t.id] else { return }
                    if abs(current) > 105 || abs(val.predictedEndTranslation.width) > 250 {
                        let dir: CGFloat = (current >= 0 ? 1 : -1)
                        withAnimation(.easeOut(duration: 0.18)) { dragOffsets[t.id] = dir * 440 }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { closeCard(t) }
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) { dragOffsets[t.id] = 0 }
                    }
                }
        )
    }

    private func closeCard(_ t: AvTab) {
        avHaptic(.light)
        let saved: AvClosedTabSnapshot? = (!t.isPrivate && !t.isStartPage && !t.urlString.isEmpty)
            ? AvClosedTabSnapshot(title: t.title, url: t.urlString, isPrivate: t.isPrivate, isStartPage: false)
            : nil
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            dragOffsets.removeValue(forKey: t.id)
            vm.close(t)
        }
        if let saved = saved {
            undoWork?.cancel()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { undoInfo = saved }
            let w = DispatchWorkItem {
                withAnimation(.easeOut(duration: 0.25)) { undoInfo = nil }
            }
            undoWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: w)
        }
    }
}


private final class AvFaviconCache {
    static let shared = AvFaviconCache()
    private let mem = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: [(UIImage?) -> Void]] = [:]
    private let diskDir: URL

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskDir = base.appendingPathComponent("AvFavicons", isDirectory: true)
        mem.countLimit = 96
        mem.totalCostLimit = 6 * 1024 * 1024
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    func purgeMemory() { mem.removeAllObjects() }

    private func fileURL(for key: String) -> URL {
        let safe = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return diskDir.appendingPathComponent("\(String(safe.prefix(90))).png")
    }

    static func faviconURL(for siteURL: String) -> URL? {
        guard let host = URL(string: siteURL)?.host, !host.isEmpty else { return nil }
        return URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\(host)")
    }

    func cachedImage(for siteURL: String) -> UIImage? {
        guard let url = Self.faviconURL(for: siteURL) else { return nil }
        let key = url.absoluteString as NSString
        return mem.object(forKey: key)
    }

    private func finish(_ key: String, image: UIImage?) {
        if let image {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 65536
            mem.setObject(image, forKey: key as NSString, cost: cost)
        }
        lock.lock()
        let callbacks = inFlight.removeValue(forKey: key) ?? []
        lock.unlock()
        DispatchQueue.main.async { callbacks.forEach { $0(image) } }
    }

    func load(for siteURL: String, completion: @escaping (UIImage?) -> Void) {
        if let hit = cachedImage(for: siteURL) {
            completion(hit)
            return
        }
        guard let url = Self.faviconURL(for: siteURL) else {
            completion(nil)
            return
        }
        let key = url.absoluteString
        lock.lock()
        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[key] = [completion]
        lock.unlock()

        DispatchQueue.global(qos: .utility).async {
            let file = self.fileURL(for: key)
            if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
                self.finish(key, image: image)
                return
            }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                let image = data.flatMap { UIImage(data: $0) }
                if image != nil { try? data?.write(to: file, options: .atomic) }
                self.finish(key, image: image)
            }.resume()
        }
    }

    func prefetch(favorites: [AvFavorite]) {
        for fav in favorites.prefix(8) { load(for: fav.url) { _ in } }
    }
}

private struct AvWallpaperCanvas: View {
    let size: CGSize
    let priv: Bool
    var body: some View {
        if priv { AvPrivateBackdrop(size: size, priv: true) }
        else { AvHomeBackdrop().frame(width: max(1, size.width), height: max(1, size.height)) }
    }
}

private struct AvPrivateBackdrop: View {
    let size: CGSize
    let priv: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: priv
                    ? [Color(avHex: "#1C1F2B"), Color(avHex: "#12141C")]
                    : [Color(avHex: "#D6A3AD"), Color(avHex: "#452336"), Color(avHex: "#4B5D6B")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Path { p in
                p.move(to: CGPoint(x: size.width * 0.72, y: 0))
                p.addLine(to: CGPoint(x: size.width, y: 0))
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.addLine(to: CGPoint(x: size.width * 0.18, y: size.height))
                p.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: priv
                        ? [Color(avHex: "#2C3245").opacity(0.6), Color(avHex: "#181C26").opacity(0.9)]
                        : [Color(avHex: "#3B1F30").opacity(0.85), Color(avHex: "#5A6C7A").opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .frame(width: max(1, size.width), height: max(1, size.height))
    }
}

private struct AvWallpaper: View {
    var priv: Bool
    var body: some View {
        GeometryReader { g in
            AvWallpaperCanvas(size: g.size, priv: priv)
        }
        .ignoresSafeArea()
    }
}

private struct AvFavTile: View {
    let item: AvFavorite
    var size: CGFloat = 68
    var forSnapshot: Bool = false
    @State private var loaded: UIImage?

    private var displayImage: UIImage? {
        forSnapshot
            ? AvFaviconCache.shared.cachedImage(for: item.url)
            : (loaded ?? AvFaviconCache.shared.cachedImage(for: item.url))
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Color(avHex: item.colorHex))
            if let img = displayImage {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(.white)
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size * 0.62, height: size * 0.62)
                }
            } else {
                Text(String(item.title.prefix(1)).uppercased())
                    .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 5, y: 3)
        .onAppear {
            guard !forSnapshot, displayImage == nil else { return }
            AvFaviconCache.shared.load(for: item.url) { img in
                if let img = img { loaded = img }
            }
        }
    }
}

private struct AvStartPageSnapshotView: View {
    @AppStorage("home.columns") private var columns = 4
    let fullSize: CGSize
    let topInset: CGFloat
    let isPrivate: Bool
    let showAllFavs: Bool
    let favorites: [AvFavorite]
    let section: AvStartSection
    let readingCount: Int
    let historyCount: Int
    let downloadsCount: Int

    var body: some View {
        ZStack(alignment: .topLeading) {
            AvWallpaperCanvas(size: fullSize, priv: isPrivate)
            VStack(alignment: .leading, spacing: 20) {
                Spacer().frame(height: max(16, topInset + 68))

                switch section {
                case .favorites:
                    AvHomeTitle(priv: isPrivate)
                    HStack {
                        Text(isPrivate ? "Private Favorites" : "Favorites")
                            .font(.title2.bold())
                            .foregroundColor(.white)
                        Spacer()
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(.white.opacity(0.85))
                            .padding(.trailing, 8)
                        HStack(spacing: 4) {
                            Text(showAllFavs ? "Show Less" : "Show More").font(.subheadline.bold())
                            Image(systemName: showAllFavs ? "chevron.down" : "chevron.right").font(.caption.bold())
                        }
                        .foregroundColor(.white.opacity(0.92))
                    }

                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                        spacing: 18
                    ) {
                        ForEach(showAllFavs ? favorites : Array(favorites.prefix(columns * 2))) { item in
                            VStack(spacing: 7) {
                                AvFavTile(item: item, size: columns == 5 ? 48 : (columns == 4 ? 60 : 68), forSnapshot: true)
                                Text(item.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .frame(height: 32, alignment: .top)
                            }
                        }
                    }

                case .bookmarks:
                    snapshotSection(title: "Bookmarks", subtitle: "\(favorites.count) saved", icon: "book.fill")
                case .readingList:
                    snapshotSection(title: "Reading List", subtitle: "\(readingCount) saved pages", icon: "eyeglasses")
                case .history:
                    snapshotSection(title: "History", subtitle: "\(historyCount) entries", icon: "clock.fill")
                case .downloads:
                    snapshotSection(title: "Downloads", subtitle: "\(downloadsCount) files", icon: "arrow.down.circle.fill")
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
        }
        .frame(width: fullSize.width, height: fullSize.height)
        .clipped()
    }

    private func snapshotSection(title: String, subtitle: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold()).foregroundColor(.white)
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundColor(.white.opacity(0.88))
                Text(subtitle)
                    .font(.subheadline.bold())
                    .foregroundColor(.white.opacity(0.82))
                Spacer()
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.36)))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
        }
    }
}

private struct AvHomeTitle: View {
    let priv: Bool
    var body: some View {
        Label(priv ? "Private" : "Avenger", systemImage: priv ? "eyeglasses" : "mountain.2.fill")
            .font(.system(.title2, design: .rounded).weight(.bold))
            .foregroundColor(.white).shadow(color: .black.opacity(0.28), radius: 3, y: 1)
            .lineLimit(1).minimumScaleFactor(0.7)
    }
}

private struct AvStartPage: View {
    @AppStorage("home.order") private var order = AvWidgets.standard
    @AppStorage("home.hidden") private var hidden = "Frequent|Recently Closed|Reading List"
    var palette = AvPalette()
    @Environment(\.accessibilityReduceTransparency) private var opaqueHome
    private var highlight: Color { vm.isPrivate ? Color(red: 0.84, green: 0.73, blue: 1) : AvDesign.accent(palette.rgb, dark: true) }
    @AppStorage("home.columns") private var columns = 4
    @AppStorage("home.clock") private var clock = false
    @AppStorage("home.recent") private var recent = true
    @AppStorage("home.downloads") private var downloads = false
    @State private var customizing = false
    @State private var deleting: AvDownloadItem?
    @ObservedObject var vm: AvBrowserStore
    @ObservedObject var dl: AvDownloadManager
    var chromeOpacity: Double = 1.0
    var openTransfers: () -> Void
    var barAtTop: Bool = false
    var onOpen: (String) -> Void
    var onAddFav: () -> Void
    var onSettings: () -> Void
    var onExport: (URL) -> Void
    var onPlay: (URL) -> Void
    var onPreview: (URL) -> Void

    var body: some View {
        ZStack {
            AvWallpaper(priv: vm.isPrivate)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    HStack(spacing: 0) {
                        ForEach(AvStartSection.allCases, id: \.self) { sec in
                            Button { withAnimation { vm.startSection = sec } } label: {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: sec.iconName)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(vm.startSection == sec ? highlight : .white)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 36)
                                        .background {
                                            if vm.startSection == sec {
                                                Capsule().fill(Color.black.opacity(0.43))
                                                    .overlay(Capsule().strokeBorder(highlight.opacity(0.55), lineWidth: 1))
                                                    .allowsHitTesting(false)
                                            }
                                        }
                                    if sec == .downloads && dl.activeCount > 0 {
                                        Circle().fill(.blue).frame(width: 8, height: 8).offset(x: -8, y: 6)
                                    }
                                }
                                .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel(Text(sec.label))
                            .accessibilityAddTraits(vm.startSection == sec ? .isSelected : [])
                            .accessibilityValue(Text(sec == .downloads && dl.activeCount > 0 ? "\(dl.activeCount) active" : ""))
                        }
                    }
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background {
                        Capsule().fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(Color.black.opacity(opaqueHome ? 0.85 : 0.28)))
                            .overlay(Capsule().strokeBorder(AvDesign.edge, lineWidth: 0.8))
                            .allowsHitTesting(false)
                    }
                    Button(action: onSettings) {
                        Image(systemName: vm.adBlocker ? "shield.lefthalf.filled" : "gearshape.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(vm.adBlocker ? .green : .white)
                            .frame(width: 44, height: 44)
                            .avCircle()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, barAtTop ? 116 : 10)
                .padding(.bottom, 14)
                .opacity(chromeOpacity)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        switch vm.startSection {
                        case .favorites: favView
                        case .bookmarks: bookmarksView
                        case .readingList: readingView
                        case .history: historyView
                        case .downloads: AvFilesGate { downloadsView }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, barAtTop ? 24 : 132)
                }
            }
        }
        .confirmationDialog("Delete this download and its file?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete", role: .destructive) { dl.delete(item) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $customizing) { AvCustomize() }
        .onAppear { AvFaviconCache.shared.prefetch(favorites: vm.favorites) }
        .onChange(of: vm.favorites.map(\.url)) { _ in AvFaviconCache.shared.prefetch(favorites: vm.favorites) }
    }

    private var favView: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    AvHomeTitle(priv: vm.isPrivate)
                    if clock {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(context.date, style: .time).font(.subheadline.weight(.medium))
                                .monospacedDigit().foregroundColor(.white.opacity(0.92))
                        }
                    }
                }
                Spacer(minLength: 0)
                Button { customizing = true } label: {
                    Image(systemName: "slider.horizontal.3").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44).avCircle(true).contentShape(Rectangle())
                }.accessibilityLabel("Customize")
            }.padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(vm.isPrivate ? "Private Favorites" : "Favorites").font(AvDesign.title).foregroundColor(.white)
                Spacer(minLength: 0)
                Button(action: onAddFav) {
                    Image(systemName: "plus.circle.fill").font(.title3).foregroundColor(highlight)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Add favorite")
                if vm.favorites.count > columns * 2 {
                Button { withAnimation { vm.showAllFavs.toggle() } } label: {
                    HStack(spacing: 4) { Text(vm.showAllFavs ? "Show Less" : "Show More").font(.subheadline.bold()); Image(systemName: vm.showAllFavs ? "chevron.down" : "chevron.right").font(.caption.bold()) }.foregroundColor(.white.opacity(0.92))
                }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 12) {
                ForEach(vm.showAllFavs ? vm.favorites : Array(vm.favorites.prefix(columns * 2))) { item in
                    Button { onOpen(item.url) } label: {
                        VStack(spacing: 7) {
                            AvFavTile(item: item, size: columns == 5 ? 42 : (columns == 4 ? 54 : 62))
                            Text(item.title).font(.caption.weight(.medium)).foregroundColor(.white).lineLimit(2).minimumScaleFactor(0.82).multilineTextAlignment(.center).frame(minHeight: 32, alignment: .top)
                        }
                    }
                        .draggable(item.id.uuidString)
                        .dropDestination(for: String.self) { ids, _ in
                            var items = vm.favorites
                            guard let from = items.firstIndex(where: { $0.id.uuidString == ids.first }),
                                  let to = items.firstIndex(where: { $0.id == item.id }) else { return false }
                            let moved = items.remove(at: from)
                            items.insert(moved, at: to)
                            vm.favorites = items
                            return true
                        }
                    .contextMenu {
                        Button { onOpen(item.url) } label: { Label("Open", systemImage: "safari") }
                        Button {
                                if let index = vm.favorites.firstIndex(where: { $0.id == item.id }) {
                                    var reordered = vm.favorites
                                    reordered.remove(at: index)
                                    reordered.insert(item, at: 0)
                                    vm.favorites = reordered
                                }
                            } label: { Label("Move to Front", systemImage: "arrow.up.to.line") }
                            Button(role: .destructive) { vm.favorites.removeAll { $0.id == item.id } } label: { Label("Remove", systemImage: "trash") }
                    }
                }
            }
            }
            .padding(.horizontal, 10).padding(.top, 5).padding(.bottom, 10)
            .background {
                AvDesign.card.fill(Color.black.opacity(opaqueHome ? 0.86 : 0.24))
                    .overlay(AvDesign.card.strokeBorder(Color.white.opacity(0.17), lineWidth: 0.8))
                    .allowsHitTesting(false)
            }
            if vm.isPrivate {
                Label("Private tabs stay out of your history and saved sessions. Downloads stay on your device.", systemImage: "eyeglasses")
                    .font(.footnote).padding().background(.black.opacity(0.35), in: AvDesign.card)
            } else {
                ForEach(AvWidgets.names(order), id: \.self) { name in
                    if !hidden.components(separatedBy: "|").contains(name) { widget(name) }
                }
            }
        }.foregroundColor(.white)
    }

    @ViewBuilder private func widget(_ name: String) -> some View {
        switch name {
        case "Protection":
            Button(action: onSettings) {
                Label("\(AvWeek.count) ads blocked in the last 7 days", systemImage: "checkmark.shield")
                    .font(.subheadline.bold()).padding(12).background(.black.opacity(0.3), in: Capsule())
            }
        case "Continue Browsing": if recent { recentCards }
        case "Downloads":
            if downloads {
                Button(action: openTransfers) {
                    Label("Downloads · \(dl.activeCount) active", systemImage: "arrow.down.circle")
                        .padding().background(.black.opacity(0.32), in: AvDesign.card)
                }
            }
        default:
            let links = widgetLinks(name)
            if !links.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(name).font(.headline)
                    ForEach(links.indices, id: \.self) { i in
                        Button { onOpen(links[i].1) } label: {
                            Label(links[i].0, systemImage: "arrow.up.right").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding().background(.black.opacity(0.32), in: AvDesign.card)
            }
        }
    }
    private func widgetLinks(_ name: String) -> [(String, String)] {
        if name == "Reading List" { return vm.readingList.prefix(4).map { ($0.title, $0.url) } }
        if name == "Recently Closed" { return vm.recentlyClosed.prefix(4).map { ($0.title, $0.url) } }
        let sites = Dictionary(grouping: vm.history.prefix(500)) { URL(string: $0.url)?.host ?? "" }
        return sites.values.sorted { $0.count > $1.count }.prefix(4).compactMap { entries in
            guard let first = entries.first else { return nil }
            return (first.title, first.url)
        }
    }

    @ViewBuilder private var recentCards: some View {
        let tabs = vm.normalTabs.filter { !$0.isStartPage && !$0.urlString.isEmpty }
            .sorted { $0.lastUsed > $1.lastUsed }.prefix(4)
        if !tabs.isEmpty {
            Text("Continue Browsing").font(.title3.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(tabs) { tab in
                        Button { vm.select(tab) } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                ZStack {
                                    Color.white.opacity(0.12)
                                    if let image = tab.snapshot {
                                        Image(uiImage: image).resizable().scaledToFill()
                                            .frame(width: 156, height: 88, alignment: .top).clipped()
                                    } else { Image(systemName: "globe").font(.largeTitle) }
                                }.frame(width: 156, height: 88)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tab.title).font(.subheadline.bold())
                                    Text(tab.displayHost).font(.caption).opacity(0.8)
                                }.lineLimit(1).padding(10)
                            }.frame(width: 156, alignment: .leading).background(Color.black.opacity(0.38))
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                    }
                }
            }
        }
    }

    private var bookmarksView: some View {
        AvLibraryList(title: "Bookmarks", items: vm.favorites, emptyText: "Add a favorite to see it here.",
                      onOpen: onOpen, onRemove: { id in vm.favorites.removeAll { $0.id == id } },
                      onAdd: onAddFav)
    }

    private var readingView: some View {
        AvLibraryList(title: "Reading List", items: vm.readingList, emptyText: "Save pages from the page menu.",
                      onOpen: onOpen, onRemove: { id in vm.readingList.removeAll { $0.id == id } })
    }

    private var historyView: some View {
        AvLibraryList(title: "History", items: vm.history, emptyText: "No history entries.",
                      onOpen: onOpen, onRemove: { id in vm.history.removeAll { $0.id == id } },
                      onClear: { vm.history.removeAll() })
    }

    private var downloadsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: openTransfers) { Label("Manage Downloads", systemImage: "arrow.down.circle").font(.title2.bold()).foregroundColor(.white) }
            box {
                if dl.items.isEmpty { empty("No downloads yet.") }
                else { ForEach(dl.items) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Image(systemName: item.category.icon).foregroundColor(.white.opacity(0.8)); VStack(alignment: .leading) { Text(item.title).font(.subheadline.bold()).foregroundColor(.white).lineLimit(1); Text("\(item.qualityLabel) • \(item.totalBytes > 0 ? avFmtBytes(item.totalBytes) : item.status.rawValue.capitalized)").font(.caption).foregroundColor(.white.opacity(0.7)) }; Spacer(); Button { deleting = item } label: { Image(systemName: "trash").foregroundColor(.white.opacity(0.65)) } }
                        if [.downloading,.merging,.converting].contains(item.status) {
                            ProgressView(value: item.progress).tint(item.status == .converting ? .green : .blue)
                            HStack {
                                Text(avFmtSizeLine(item)).font(.caption2.monospacedDigit()).foregroundColor(.white.opacity(0.85))
                                Spacer()
                                if item.status == .downloading {
                                    Text(avFmtSpeedLine(item) + item.eta).font(.caption2.bold().monospacedDigit()).foregroundColor(.cyan)
                                }
                            }
                            if let note = item.statusNote, !note.isEmpty {
                                Text(note).font(.caption2).foregroundColor(.orange).lineLimit(1)
                            }
                            if item.status == .downloading {
                                HStack(spacing: 8) {
                                    Button("Pause") { dl.pause(item.id) }.font(.caption2.bold()).foregroundColor(.orange)
                                    Button("Cancel") { dl.cancel(item.id) }.font(.caption2.bold()).foregroundColor(.red)
                                }
                            }
                        } else if item.status == .queued { Button("Queued · Manage") { openTransfers() }.foregroundColor(.white) }
                        else if [.paused,.waitingForNetwork,.failed].contains(item.status) {
                            HStack(spacing: 10) {
                                Button { dl.resume(item.id) } label: { Label("Resume", systemImage: "play.fill").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(.blue)) }
                                if !item.refererURL.isEmpty { Button { onOpen(item.refererURL) } label: { Label("Refresh", systemImage: "arrow.clockwise").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avCapsule() } }
                            }
                        } else if item.status == .completed {
                            let url = dl.fileURL(for: item)
                            HStack(spacing: 8) {
                                if item.detectedType == "zip" { Button("Extract ZIP") { dl.extract(item); openTransfers() }.disabled(dl.extracting) }
                                else if item.category == .video { Button { onPlay(url) } label: { Label("Play", systemImage: "play.fill").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(.blue)) } }
                                else { Button { onPreview(url) } label: { Label("Preview", systemImage: "eye.fill").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(.blue)) } }
                                if item.category == .image { Button { AvPhotoSaver.save(fileURL: url) { _, m in vm.showToast(m) } } label: { Label("Photos", systemImage: "photo.badge.plus").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avCapsule() } }
                                Button { onExport(url) } label: { Label("Files", systemImage: "folder.badge.plus").font(.caption.bold()).foregroundColor(.white).padding(.horizontal, 12).padding(.vertical, 6).avCapsule() }
                            }
                        }
                    }.padding(.vertical, 6)
                    if item.id != dl.items.last?.id { Divider().background(.white.opacity(0.15)) }
                } }
            }
        }
    }
    private func box<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { c() }.padding(16)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.ultraThinMaterial).overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.28))))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
    }
    private func empty(_ s: String) -> some View { Text(s).font(.subheadline).foregroundColor(.white.opacity(0.7)).frame(maxWidth: .infinity).padding(.vertical, 20) }
}


// MARK: - Address Bar Suggestions

enum AvSuggestionKind: Equatable {
    case historySearch
    case historyURL
    case switchToTab
    case favorite
    case popularSite
    case webCompletion
    case directURL
}

enum AvPasteKind: Equatable {
    case none
    case url
    case text
}

struct AvAddressSuggestion: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let fillText: String
    let target: String
    let kind: AvSuggestionKind
    var historyIDs: [UUID] = []
    var tabID: UUID? = nil

    var isDeletable: Bool {
        kind == .historySearch || kind == .historyURL
    }

    var icon: String {
        switch kind {
        case .historySearch: return "clock.arrow.circlepath"
        case .historyURL: return "clock"
        case .switchToTab: return "arrow.right.square.fill"
        case .favorite: return "star.fill"
        case .popularSite: return "globe"
        case .webCompletion: return "magnifyingglass"
        case .directURL: return "arrow.up.right.circle.fill"
        }
    }

    var iconColor: Color {
        switch kind {
        case .historySearch, .historyURL: return .cyan
        case .switchToTab: return .mint
        case .favorite: return .yellow
        case .popularSite: return Color(red: 0.45, green: 0.78, blue: 1.0)
        case .webCompletion: return .white.opacity(0.8)
        case .directURL: return .green
        }
    }

    var badge: String? {
        switch kind {
        case .historySearch, .historyURL: return "History"
        case .switchToTab: return "Switch Tab"
        case .favorite: return "Favorite"
        case .popularSite: return "Site"
        case .directURL: return "Open"
        case .webCompletion: return nil
        }
    }
}

private struct AvSugHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct AvTypingDots: View {
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { idx in
                Circle()
                    .fill(Color.cyan.opacity(0.88))
                    .frame(width: 5, height: 5)
                    .scaleEffect(pulse ? 1.0 : 0.45)
                    .opacity(pulse ? 1.0 : 0.32)
                    .animation(
                        .easeInOut(duration: 0.52)
                            .repeatForever(autoreverses: true)
                            .delay(Double(idx) * 0.14),
                        value: pulse
                    )
            }
        }
        .onAppear { pulse = true }
    }
}

private func avHighlightMatch(_ text: String, query: String, tint: Color) -> AttributedString {
    var attr = AttributedString(text)
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return attr }

    let lowerText = text.lowercased()
    let lowerQ = q.lowercased()
    var matchRange: Range<String.Index>?

    if lowerText.hasPrefix(lowerQ) {
        matchRange = text.range(of: q, options: [.anchored, .caseInsensitive])
    } else {
        var cursor = text.startIndex
        while let r = text.range(of: q, options: .caseInsensitive, range: cursor..<text.endIndex) {
            if r.lowerBound == text.startIndex {
                matchRange = r
                break
            }
            let prev = text[text.index(before: r.lowerBound)]
            if !prev.isLetter && !prev.isNumber {
                matchRange = r
                break
            }
            cursor = r.upperBound
        }
        if matchRange == nil {
            matchRange = text.range(of: q, options: .caseInsensitive)
        }
    }

    if let mr = matchRange, let ar = Range(mr, in: attr) {
        attr[ar].foregroundColor = tint
        attr[ar].font = .system(size: 15, weight: .bold)
    }
    return attr
}

@MainActor
final class AvSuggestionEngine: ObservableObject {
    @Published var localItems: [AvAddressSuggestion] = []
    @Published var webItems: [AvAddressSuggestion] = []
    @Published var recentSearches: [String] = []
    @Published var topFavorites: [AvFavorite] = []
    @Published var pasteKind: AvPasteKind = .none
    @Published var isZeroState = false
    @Published var isLoadingWeb = false
    @Published var activeQuery = ""

    private var fetchTask: Task<Void, Never>?

    var hasAnyContent: Bool {
        if isZeroState {
            return pasteKind != .none || !topFavorites.isEmpty || !recentSearches.isEmpty
        }
        return !localItems.isEmpty || !webItems.isEmpty || isLoadingWeb
    }

    // Add or remove quick-match websites here anytime
    private static let popularSites: [(name: String, domain: String)] = [
        ("Google", "google.com"),
        ("Google Gemini", "gemini.google.com"),
        ("Gmail", "mail.google.com"),
        ("GitHub", "github.com"),
        ("GeeksforGeeks", "geeksforgeeks.org"),
        ("YouTube", "youtube.com"),
        ("Wikipedia", "wikipedia.org"),
        ("ChatGPT", "chatgpt.com"),
        ("Instagram", "instagram.com"),
        ("Reddit", "reddit.com"),
        ("Stack Overflow", "stackoverflow.com"),
        ("LinkedIn", "linkedin.com"),
        ("Netflix", "netflix.com"),
        ("Amazon", "amazon.com"),
        ("Apple", "apple.com"),
        ("Bing", "bing.com"),
        ("DuckDuckGo", "duckduckgo.com"),
        ("Speedtest", "speedtest.net"),
        ("Fast.com", "fast.com"),
        ("123Apps", "123apps.com"),
        ("TinyWow", "tinywow.com"),
        ("X (Twitter)", "x.com")
    ]

    func clear() {
        fetchTask?.cancel()
        fetchTask = nil
        isLoadingWeb = false
        isZeroState = false
        activeQuery = ""
        localItems = []
        webItems = []
        recentSearches = []
        topFavorites = []
        pasteKind = .none
    }

    func prepareZeroState(history: [AvHistoryEntry], favorites: [AvFavorite], isPrivate: Bool) {
        fetchTask?.cancel()
        fetchTask = nil
        isLoadingWeb = false
        activeQuery = ""

        var searches: [String] = []
        var seen = Set<String>()
        for entry in (isPrivate ? [] : history) {
            if let sq = Self.extractSearchQuery(from: entry.url) {
                let key = sq.lowercased()
                if seen.insert(key).inserted {
                    searches.append(sq)
                    if searches.count >= 6 { break }
                }
            }
        }

        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
            isZeroState = true
            localItems = []
            webItems = []
            recentSearches = searches
            topFavorites = Array(favorites.prefix(8))
        }
        refreshPasteState()
    }

    func refreshPasteState() {
        let pb = UIPasteboard.general
        pb.detectPatterns(for: [\UIPasteboard.DetectedValues.probableWebURL]) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.isZeroState else { return }
                if case .success(let patterns) = result, !patterns.isEmpty {
                    self.pasteKind = .url
                } else if pb.hasStrings {
                    self.pasteKind = .text
                } else {
                    self.pasteKind = .none
                }
            }
        }
    }

    func removeLocalItem(id: String) {
        localItems.removeAll { $0.id == id }
    }

    func update(
        query raw: String,
        history: [AvHistoryEntry],
        favorites: [AvFavorite],
        openTabs: [AvTab],
        activeTabID: UUID,
        isPrivate: Bool
    ) {
        fetchTask?.cancel()
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            prepareZeroState(history: history, favorites: favorites, isPrivate: isPrivate)
            return
        }

        let built = buildLocal(
            query: query,
            history: isPrivate ? [] : history,
            favorites: favorites,
            openTabs: openTabs,
            activeTabID: activeTabID
        )

        // Reverse so #1 best match (History) sits at the bottom right above the thumb
        let bottomUpLocal = Array(built.items.reversed())
        let seenLocal = built.seen
        let histCount = built.historyCount
        let ql = query.lowercased()

        let remote = !isPrivate && AvSearchProvider.current == .google && AvPolicy.suggests(query)
            && UserDefaults.standard.bool(forKey: "av.remoteSuggestions")
        // Update local rows immediately and keep them untouched when web results arrive
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isZeroState = false
            activeQuery = query
            localItems = bottomUpLocal
            // Keep existing web rows trimmed cleanly until the fresh response arrives
            webItems = !remote ? [] : webItems.filter { $0.title.lowercased().hasPrefix(ql) }.prefix(2).map { $0 }
            isLoadingWeb = remote
        }

        // Private tabs remain strictly local-only (no live keystrokes sent to Google)
        guard remote else { return }

        fetchTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }

            let words = await Self.fetchWebCompletions(for: query)
            guard !Task.isCancelled else { return }

            var seenKeys = seenLocal
            var topDownWeb: [AvAddressSuggestion] = []
            let maxWeb = (histCount == 0) ? 4 : 3

            for word in words {
                if topDownWeb.count >= maxWeb { break }
                let clean = word.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = "q:\(clean.lowercased())"
                guard !clean.isEmpty, seenKeys.insert(key).inserted else { continue }
                topDownWeb.append(
                    AvAddressSuggestion(
                        id: "web_\(clean.lowercased())",
                        title: clean,
                        subtitle: "Search " + AvSearchProvider.current.rawValue,
                        fillText: clean,
                        target: clean,
                        kind: .webCompletion
                    )
                )
            }

            if topDownWeb.isEmpty && bottomUpLocal.isEmpty {
                topDownWeb.append(
                    AvAddressSuggestion(
                        id: "fallback_\(ql)",
                        title: query,
                        subtitle: "Search the web",
                        fillText: query,
                        target: query,
                        kind: .webCompletion
                    )
                )
            }

            // Mutate ONLY webItems so pinned local rows never shift under your thumb
            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                self.webItems = Array(topDownWeb.reversed())
                self.isLoadingWeb = false
            }
        }
    }

    private func buildLocal(
        query: String,
        history: [AvHistoryEntry],
        favorites: [AvFavorite],
        openTabs: [AvTab],
        activeTabID: UUID
    ) -> (items: [AvAddressSuggestion], historyCount: Int, seen: Set<String>) {
        let ql = query.lowercased()
        var out: [AvAddressSuggestion] = []
        var seen = Set<String>()

        func add(_ item: AvAddressSuggestion, key: String) -> Bool {
            let k = key.lowercased()
            guard !k.isEmpty, seen.insert(k).inserted else { return false }
            out.append(item)
            return true
        }

        // 1. Search History (group duplicate URLs/queries so swipe-to-delete removes all copies)
        var histGroups: [String: (item: AvAddressSuggestion, exact: Bool, order: Int)] = [:]
        var nextOrder = 0

        for entry in history {
            if let sq = Self.extractSearchQuery(from: entry.url) {
                let sql = sq.lowercased()
                let isExact = sql.hasPrefix(ql)
                guard isExact || Self.anyWordStarts(sql, with: ql) else { continue }
                let key = "q:\(sql)"
                if var existing = histGroups[key] {
                    existing.item.historyIDs.append(entry.id)
                    histGroups[key] = existing
                } else {
                    histGroups[key] = (
                        item: AvAddressSuggestion(
                            id: "hs_\(sql)",
                            title: sq,
                            subtitle: "Search history",
                            fillText: sq,
                            target: sq,
                            kind: .historySearch,
                            historyIDs: [entry.id]
                        ),
                        exact: isExact,
                        order: nextOrder
                    )
                    nextOrder += 1
                }
            } else {
                let host = Self.cleanHost(from: entry.url)
                let hl = host.lowercased()
                let tl = entry.title.lowercased()
                let isExact = hl.hasPrefix(ql) || tl.hasPrefix(ql)
                guard isExact || Self.anyWordStarts(tl, with: ql) else { continue }
                let key = "h:\(hl)"
                if var existing = histGroups[key] {
                    existing.item.historyIDs.append(entry.id)
                    histGroups[key] = existing
                } else {
                    let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? host : entry.title
                    histGroups[key] = (
                        item: AvAddressSuggestion(
                            id: "hu_\(hl)",
                            title: title,
                            subtitle: host,
                            fillText: host,
                            target: entry.url,
                            kind: .historyURL,
                            historyIDs: [entry.id]
                        ),
                        exact: isExact,
                        order: nextOrder
                    )
                    nextOrder += 1
                }
            }
        }

        let sortedHist = histGroups.values.sorted { a, b in
            if a.exact != b.exact { return a.exact }
            return a.order < b.order
        }

        var histAdded = 0
        for g in sortedHist {
            if histAdded >= 4 { break }
            let key = g.item.kind == .historySearch
                ? "q:\(g.item.title.lowercased())"
                : "h:\(g.item.subtitle.lowercased())"
            if add(g.item, key: key) { histAdded += 1 }
        }

        // 2. Direct URL when user types a domain (e.g. gemini.com)
        if !query.contains(" ") && query.contains(".") && !query.hasSuffix(".") {
            let full = (ql.hasPrefix("http://") || ql.hasPrefix("https://")) ? query : "https://\(query)"
            let host = Self.cleanHost(from: full)
            _ = add(
                AvAddressSuggestion(
                    id: "dir_\(host.lowercased())",
                    title: "Open \(host)",
                    subtitle: full,
                    fillText: host,
                    target: full,
                    kind: .directURL
                ),
                key: "h:\(host)"
            )
        }

        // 3. Switch to already-open tab
        var tabAdded = 0
        for tab in openTabs where tabAdded < 2 && tab.id != activeTabID && !tab.isStartPage && !tab.urlString.isEmpty {
            let host = Self.cleanHost(from: tab.urlString)
            let hl = host.lowercased()
            let tl = tab.title.lowercased()
            if hl.hasPrefix(ql) || tl.hasPrefix(ql) || Self.anyWordStarts(tl, with: ql) {
                let title = tab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? host : tab.title
                let item = AvAddressSuggestion(
                    id: "tab_\(tab.id.uuidString)",
                    title: title,
                    subtitle: host,
                    fillText: host,
                    target: tab.urlString,
                    kind: .switchToTab,
                    tabID: tab.id
                )
                if add(item, key: "h:\(hl)") { tabAdded += 1 }
            }
        }

        // 4. Matching Favorites & Popular Websites
        var linkAdded = 0
        for fav in favorites where linkAdded < 3 {
            let host = Self.cleanHost(from: fav.url)
            let hl = host.lowercased()
            let tl = fav.title.lowercased()
            if hl.hasPrefix(ql) || tl.hasPrefix(ql) || Self.anyWordStarts(tl, with: ql) {
                let item = AvAddressSuggestion(
                    id: "fav_\(hl)",
                    title: fav.title,
                    subtitle: host,
                    fillText: host,
                    target: fav.url,
                    kind: .favorite
                )
                if add(item, key: "h:\(hl)") { linkAdded += 1 }
            }
        }

        for site in Self.popularSites where linkAdded < 3 {
            let dl = site.domain.lowercased()
            let nl = site.name.lowercased()
            if dl.hasPrefix(ql) || nl.hasPrefix(ql) || Self.anyWordStarts(nl, with: ql) {
                let item = AvAddressSuggestion(
                    id: "pop_\(dl)",
                    title: site.domain,
                    subtitle: site.name,
                    fillText: site.domain,
                    target: "https://\(site.domain)",
                    kind: .popularSite
                )
                if add(item, key: "h:\(dl)") { linkAdded += 1 }
            }
        }

        return (out, histAdded, seen)
    }

    private static func anyWordStarts(_ text: String, with prefix: String) -> Bool {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(prefix) }
    }

    private static func cleanHost(from urlString: String) -> String {
        guard let host = URL(string: urlString)?.host else {
            return urlString
                .replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
                .replacingOccurrences(of: "www.", with: "")
        }
        return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func extractSearchQuery(from urlString: String) -> String? {
        guard let comps = URLComponents(string: urlString),
              let host = comps.host?.lowercased() else { return nil }
        let isSearch = host.contains("google.") || host.contains("bing.") || host.contains("duckduckgo.") || host.contains("yahoo.")
        guard isSearch else { return nil }
        let key = host.contains("yahoo.") ? "p" : "q"
        guard let raw = comps.queryItems?.first(where: { $0.name == key })?.value else { return nil }
        let cleaned = raw.replacingOccurrences(of: "+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func fetchWebCompletions(for query: String) async -> [String] {
        var comps = URLComponents(string: "https://suggestqueries.google.com/complete/search")
        comps?.queryItems = [
            URLQueryItem(name: "client", value: "firefox"),
            URLQueryItem(name: "q", value: query)
        ]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        do {
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let arr = try JSONSerialization.jsonObject(with: data) as? [Any],
                  arr.count >= 2,
                  let list = arr[1] as? [String] else { return [] }
            return list
        } catch {
            return []
        }
    }
}

private struct AvSuggestionRowView: View {
    let item: AvAddressSuggestion
    let query: String
    var onSelect: (AvAddressSuggestion) -> Void
    var onFill: (AvAddressSuggestion) -> Void
    var onDelete: (AvAddressSuggestion) -> Void

    @State private var dragX: CGFloat = 0

    var body: some View {
        ZStack(alignment: .trailing) {
            if item.isDeletable && dragX < -6 {
                HStack {
                    Spacer()
                    Image(systemName: "trash.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.trailing, 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.red.opacity(min(0.88, Double(abs(dragX)) / 90.0)))
            }

            HStack(spacing: 12) {
                Button {
                    guard abs(dragX) < 6 else { return }
                    onSelect(item)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(item.iconColor)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(item.iconColor.opacity(0.16)))

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(
                                    avHighlightMatch(
                                        item.title,
                                        query: query,
                                        tint: item.kind == .webCompletion ? .white : item.iconColor
                                    )
                                )
                                .font(.system(size: 15, weight: .regular))
                                .foregroundColor(.white.opacity(0.86))
                                .lineLimit(1)
                                .contentTransition(.opacity)

                                if let badge = item.badge {
                                    Text(badge)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(item.iconColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(item.iconColor.opacity(0.18)))
                                }
                            }
                            Text(item.subtitle)
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.58))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(AvPressStyle())

                Button { onFill(item) } label: {
                    Image(systemName: "arrow.up.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.68))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(AvPressStyle())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.black.opacity(dragX < 0 ? 0.55 : 0.001))
            .offset(x: dragX)
            .simultaneousGesture(
                DragGesture(minimumDistance: 16, coordinateSpace: .local)
                    .onChanged { val in
                        guard item.isDeletable,
                              val.translation.width < 0,
                              abs(val.translation.width) > abs(val.translation.height) * 1.4 else { return }
                        dragX = max(-140, val.translation.width)
                    }
                    .onEnded { val in
                        guard item.isDeletable, dragX < 0 else { return }
                        if dragX < -72 || val.predictedEndTranslation.width < -160 {
                            withAnimation(.easeOut(duration: 0.18)) { dragX = -420 }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                                onDelete(item)
                            }
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { dragX = 0 }
                        }
                    }
            )
        }
        .clipped()
    }
}

private struct AvSuggestionsTray: View {
    @ObservedObject var engine: AvSuggestionEngine
    let isPrivate: Bool
    var onSelect: (AvAddressSuggestion) -> Void
    var onFill: (AvAddressSuggestion) -> Void
    var onDeleteHistory: (AvAddressSuggestion) -> Void
    var onOpenFavorite: (AvFavorite) -> Void
    var onRecentSearch: (String) -> Void
    var onPasteAction: () -> Void

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if isPrivate || (!engine.isZeroState && engine.isLoadingWeb) {
                HStack(spacing: 8) {
                    if isPrivate {
                        Label("Private • On-device only", systemImage: "hand.raised.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.purple.opacity(0.95))
                    }
                    Spacer()
                    if !engine.isZeroState && engine.isLoadingWeb && !isPrivate {
                        AvTypingDots()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, 3)
            }

            if engine.isZeroState {
                zeroStateContent
            } else {
                queryResultsContent
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.black.opacity(0.68))
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    (isPrivate ? Color.purple : Color.white).opacity(0.24),
                    lineWidth: 0.9
                )
        )
        .shadow(color: .black.opacity(0.42), radius: 14, y: 6)
    }

    private var zeroStateContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !engine.topFavorites.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Favorites")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                        .padding(.horizontal, 14)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(engine.topFavorites) { fav in
                                Button { onOpenFavorite(fav) } label: {
                                    VStack(spacing: 5) {
                                        AvFavTile(item: fav, size: 42)
                                        Text(fav.title)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(.white.opacity(0.9))
                                            .lineLimit(1)
                                            .frame(width: 52)
                                    }
                                }
                                .buttonStyle(AvPressStyle())
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }
            }

            if !engine.recentSearches.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Recent Searches")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                        .padding(.horizontal, 14)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(engine.recentSearches, id: \.self) { term in
                                Button { onRecentSearch(term) } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(.cyan)
                                        Text(term)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(.white.opacity(0.12)))
                                }
                                .buttonStyle(AvPressStyle())
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }
            }

            if engine.pasteKind != .none {
                Button { onPasteAction() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: engine.pasteKind == .url ? "link" : "doc.on.clipboard.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.green)
                        Text(engine.pasteKind == .url ? "Paste & Go" : "Paste & Search")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(.white.opacity(0.11)))
                }
                .buttonStyle(AvPressStyle())
                .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 12)
    }

    private var queryResultsContent: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(engine.webItems.enumerated()), id: \.element.id) { idx, item in
                        AvSuggestionRowView(
                            item: item,
                            query: engine.activeQuery,
                            onSelect: onSelect,
                            onFill: onFill,
                            onDelete: onDeleteHistory
                        )
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 6)).combined(with: .scale(scale: 0.98)),
                                removal: .opacity.combined(with: .scale(scale: 0.98))
                            )
                        )
                        if idx < engine.webItems.count - 1 {
                            Divider().background(.white.opacity(0.11)).padding(.leading, 52)
                        }
                    }

                    if !engine.webItems.isEmpty && !engine.localItems.isEmpty {
                        Divider().background(.white.opacity(0.22)).padding(.horizontal, 12)
                    }

                    ForEach(Array(engine.localItems.enumerated()), id: \.element.id) { idx, item in
                        AvSuggestionRowView(
                            item: item,
                            query: engine.activeQuery,
                            onSelect: onSelect,
                            onFill: onFill,
                            onDelete: onDeleteHistory
                        )
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 6)).combined(with: .scale(scale: 0.98)),
                                removal: .opacity.combined(with: .scale(scale: 0.98))
                            )
                        )
                        if idx < engine.localItems.count - 1 {
                            Divider().background(.white.opacity(0.11)).padding(.leading, 52)
                        }
                    }

                    Color.clear.frame(height: 1).id("avSugBottom")
                }
                .padding(.vertical, 4)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: AvSugHeightKey.self, value: g.size.height)
                    }
                )
            }
            .frame(height: contentHeight > 0 ? min(296, contentHeight) : nil)
            .clipped()
            .onPreferenceChange(AvSugHeightKey.self) { h in
                if h > 0 {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        contentHeight = h
                    }
                }
            }
            .onAppear {
                proxy.scrollTo("avSugBottom", anchor: .bottom)
            }
            .onChange(of: engine.localItems.count) { _ in
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo("avSugBottom", anchor: .bottom)
                }
            }
        }
    }
}


// MARK: - Main ContentView

struct ContentView: View {
    @State private var browser: AvBrowserStore?

    var body: some View {
        Group {
            if let browser {
                AvLoadedBrowser(browser: browser)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { @MainActor in
            guard browser == nil else { return }
            let records = await Task.detached(priority: .userInitiated) {
                AvLaunchRecords()
            }.value
            guard !Task.isCancelled, browser == nil else { return }
            browser = AvBrowserStore(dl: AvDownloadManager.shared, records: records)
        }
    }
}

private struct AvLoadedBrowser: View {
    @ObservedObject private var inbox = AvCommandInbox.shared

    @MainActor private func deliver(_ ticket: UUID) async {
        for _ in 0..<360 {
            if Task.isCancelled || inbox.ticket != ticket { return }
            if UIApplication.shared.applicationState == .active, AvLock.shared.readyForCommand,
               !showSettings, !showDownloads, !quick, !vault, !reader, !voice, !isTransitioning,
               !showAddFav, !showShare, !customize, dl.pending == nil, playFile == nil, qlFile == nil,
               !vm.showVideoPicker, !isCapturing, shotResult == nil, expFile == nil {
                guard let command = inbox.take(ticket) else { return }
                if case .launch = command { return }
                focused = false
                sitePanel = false
                showTabs = false
                switcherVisible = false
                switch command {
                case .launch: break
                case .newTab:
                    vm.startSection = .favorites
                    _ = vm.newTab()
                case .privateTab:
                    let enter = {
                        AvLock.shared.privateVisible = true
                        vm.isPrivate = true
                        vm.startSection = .favorites
                        _ = vm.newTab(true)
                    }
                    if AvLock.shared.protectPrivate { AvLock.shared.authorize("Open a private tab", then: enter) }
                    else { enter() }
                case .downloads: showDownloads = true
                case .search(let text):
                    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !query.isEmpty, let url = AvSearchProvider.current.url(query) else { vm.showToast("Enter a search first"); return }
                    _ = vm.newTab()
                    openURL(url.absoluteString)
                case .website(let text):
                    guard let url = AvCommand.websiteURL(text) else { vm.showToast("Enter a valid HTTPS website"); return }
                    _ = vm.newTab()
                    openURL(url.absoluteString)
                }
                return
            }
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
        }
    }
    @AppStorage("av.lessMotion") private var lessMotion = false
    @AppStorage("av.shortcut") private var shortcut = "Automatic"
    @State private var quick = false
    @State private var voice = false
    @State private var reader = false
    @State private var vault = false
    @State private var savedSite = ""
    @State private var afterQuick: (() -> Void)?
    private var centerIcon: String {
        switch shortcut {
        case "New Tab": return "plus"
        case "Downloads": return "arrow.down.circle"
        case "Favorites": return "star"
        case "Settings": return "gearshape"
        case "Voice Search": return "mic"
        default: return vm.activeTab.isStartPage ? "plus" : "square.and.arrow.up"
        }
    }
    private func centerTap() {
        switch shortcut {
        case "Downloads": showDownloads = true
        case "Favorites": vm.activeTab.goHome(); vm.startSection = .favorites
        case "Settings": showSettings = true
        case "Voice Search": voice = true
        case "New Tab": _ = vm.newTab(); vm.startSection = .favorites
        default:
            if vm.activeTab.isStartPage { _ = vm.newTab(); vm.startSection = .favorites }
            else { showShare = true }
        }
    }
    private func leaveQuick(_ action: @escaping () -> Void) { afterQuick = action; quick = false }
    private func quickItem(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button { leaveQuick(action) } label: {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.65)
            }.frame(maxWidth: .infinity, minHeight: 66).background(.thinMaterial, in: AvDesign.tile)
        }
    }
    private var quickPanel: some View {
        NavigationStack {
            List {
                HStack {
                    quickItem("Share","square.and.arrow.up") { showShare = true }
                    quickItem("Save","bookmark") { showAddFav = true }
                    quickItem("Downloads","arrow.down.circle") { showDownloads = true }
                    quickItem("Settings","gearshape") { showSettings = true }
                }.buttonStyle(.plain).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                Section {
                    Button { leaveQuick { reader = true } } label: { Label("Reader View", systemImage: "book") }
                    Toggle("Desktop Site", isOn: Binding(get: { !vm.isMobileMode }, set: { vm.isMobileMode = !$0 }))
                    Menu("Page Zoom") {
                        ForEach([75,90,100,110,125,150,200], id: \.self) { n in
                            Button("\(n)%") { vm.activeTab.resident?.pageZoom = CGFloat(n)/100 }
                        }
                    }
                    Button("Find on Page") { leaveQuick { vm.activeTab.resident?.findInteraction?.presentFindNavigator(showingReplace: false) } }
                    Button("Voice Search") { leaveQuick { voice = true } }
                    Button("Passwords for This Site") { leaveQuick { vault = true } }
                }
                Section("Library") {
                    Button("Favorites") { leaveQuick { vm.activeTab.goHome(); vm.startSection = .favorites } }
                    Button("History") { leaveQuick { vm.activeTab.goHome(); vm.startSection = .history } }
                    Button("Reading List") { leaveQuick { vm.activeTab.goHome(); vm.startSection = .readingList } }
                    Button("Add to Reading List") { vm.addRead(vm.activeTab.title, vm.activeTab.urlString); quick = false }
                }
                Section("Tools") {
                    Button("Full-Page Screenshot") { leaveQuick { takeFullScreenshot() } }
                    Button("Download Current File") { leaveQuick { vm.activeTab.downloadCurrentPageFile() } }
                    Button("Full-Screen Video") { leaveQuick { vm.activeTab.enterFullscreen() } }
                    Button("Customize") { leaveQuick { customize = true } }
                    if let url = URL(string: vm.activeTab.urlString) { Button("Open in Safari") { leaveQuick { UIApplication.shared.open(url) } } }
                }
            }.navigationTitle(vm.activeTab.displayHost).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { quick = false } }
        }.presentationDetents([.medium,.large]).tint(palette.accent)
    }
    @ViewBuilder private func travel(_ back: Bool) -> some View {
        if let page = vm.activeTab.resident {
            let list = page.backForwardList
            let targets = back ? Array(list.backList.reversed()) : list.forwardList
            ForEach(targets.indices, id: \.self) { i in
                Button(targets[i].title ?? targets[i].url.absoluteString) { page.go(to: targets[i]) }
            }
        }
    }

    @AppStorage("bar.top") private var topBar = false
    var palette = AvPalette()
    private var theme: AvTheme { palette.theme }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("bar.mode") private var mode = "Auto"
    @State private var customize = false
    private var barAtTop: Bool { topBar && !focused && !kb.isVisible }
    private var ink: Color { focused ? .white : theme.ink }
    @ObservedObject private var vm: AvBrowserStore
    @StateObject private var dl: AvDownloadManager
    @StateObject private var kb = AvKeyboardObserver()
    @StateObject private var suggestions = AvSuggestionEngine()

    @State private var addr = ""
    @State private var focused = false
    @State private var showTabs = false
    @State private var switcherVisible = false
    @State private var tabFrames: [UUID: CGRect] = [:]
    @State private var morphing = false
    @State private var morphTab: AvTab?
    @State private var morphProgress: CGFloat = 0
    @State private var morphTargetRect: CGRect = .zero
    @State private var morphTargetCorner: CGFloat = 28
    @State private var morphSnapshot: UIImage?
    @State private var isTransitioning = false
    @State private var safeSize: CGSize = CGSize(width: UIScreen.main.bounds.width, height: UIScreen.main.bounds.height - 81)
    @State private var topInset: CGFloat = 47
    @State private var botInset: CGFloat = 34
    @State private var barDragX: CGFloat = 0
    @State private var showAddFav = false
    @State private var showShare = false
    @State private var showDownloads = false
    @State private var sitePanel = false
    @State private var showSettings = false
    @State private var isCapturing = false
    @State private var expFile: AvExportURL?
    @State private var queuedExport: AvExportURL?
    @State private var playFile: AvExportURL?
    @State private var qlFile: AvExportURL?
    @State private var shotResult: AvScreenshotResult?

    init(browser: AvBrowserStore) {
        _dl = StateObject(wrappedValue: AvDownloadManager.shared)
        _vm = ObservedObject(wrappedValue: browser)
    }

    private var permissionControls: some View {
        AvPermissionsOverlay(vm: vm, panel: $sitePanel, settings: $showSettings)
            .padding(.horizontal, 12)
            .id(vm.activeTab.id)
    }
    private var compactPill: Bool { !vm.activeTab.isStartPage && !focused && (kb.isVisible || vm.activeTab.isScrolledCompact) }
    private var dlCompleteBinding: Binding<Bool> { Binding(get: { dl.promptSaveItem != nil && (dl.promptSaveItem?.exportAfter != true || AvLock.shared.protectFiles) }, set: { if !$0 { dl.promptSaveItem = nil } }) }

    var body: some View {
        GeometryReader { geo in
        ZStack {
            Group {
                if vm.activeTab.isStartPage {
                    AvStartPage(
                        vm: vm,
                        dl: dl,
                        chromeOpacity: switcherVisible ? 0 : 1,
                        openTransfers: { showDownloads = true },
                        barAtTop: barAtTop,
                        onOpen: { openURL($0) },
                        onAddFav: { showAddFav = true },
                        onSettings: { showSettings = true },
                        onExport: { expFile = AvExportURL(url: $0) },
                        onPlay: { playFile = AvExportURL(url: $0) },
                        onPreview: { qlFile = AvExportURL(url: $0) }
                    )
                } else {
                    ZStack(alignment: .top) {
                        AvWebViewBox(webView: vm.activeTab.webView).ignoresSafeArea(vm.activeTab.isInWebFullscreen ? .all : .keyboard, edges: vm.activeTab.isInWebFullscreen ? .all : .bottom)
                    }
                    .padding(barAtTop ? .top : .bottom, vm.activeTab.isInWebFullscreen || focused || kb.isVisible ? 0 : (compactPill ? 46 : 110))
                }
            }
            if isCapturing {
                VStack { HStack(spacing: 8) { ProgressView().tint(.white); Text("Capturing full webpage...").font(.caption.bold()).foregroundColor(.white) }.padding(.horizontal, 16).padding(.vertical, 10).avCapsule(true).padding(.top, 14); Spacer() }
            } else if let toast = vm.toastMsg, !vm.activeTab.isInWebFullscreen, !showTabs {
                VStack { HStack(spacing: 6) { Image(systemName: "checkmark.shield.fill").font(.caption.bold()).foregroundColor(.green); Text(toast).font(.caption.bold()).foregroundColor(.white) }.padding(.horizontal, 14).padding(.vertical, 7).avCapsule(true).padding(.top, 10); Spacer() }.transition(.move(edge: .top).combined(with: .opacity)).allowsHitTesting(false)
            }
            if !vm.activeTab.isInWebFullscreen {
                VStack(spacing: 8) {
                    if !barAtTop { Spacer() }
                    if !showTabs && focused && suggestions.hasAnyContent {
                        AvSuggestionsTray(
                            engine: suggestions,
                            isPrivate: vm.isPrivate,
                            onSelect: { item in pickSuggestion(item) },
                            onFill: { item in
                                avHaptic(.light)
                                withAnimation(.easeOut(duration: 0.16)) { addr = item.fillText }
                                suggestions.update(
                                    query: item.fillText,
                                    history: vm.history,
                                    favorites: vm.favorites,
                                    openTabs: vm.currentTabs,
                                    activeTabID: vm.activeTab.id,
                                    isPrivate: vm.isPrivate
                                )
                            },
                            onDeleteHistory: { item in deleteSuggestionHistory(item) },
                            onOpenFavorite: { fav in openURL(fav.url) },
                            onRecentSearch: { term in openURL(term) },
                            onPasteAction: { handlePasteAction() }
                        )
                        .padding(.horizontal, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if !barAtTop && !focused && !showTabs { permissionControls }
                    if compactPill {
                        Button { vm.activeTab.isScrolledCompact = false; if kb.isVisible { focused = true; addr = vm.activeTab.urlString } } label: {
                            Text(vm.activeTab.displayHost.isEmpty ? "Search" : vm.activeTab.displayHost).font(.system(size: 14, weight: .semibold)).foregroundColor(ink).lineLimit(1).padding(.horizontal, 18).frame(minHeight: 36).modifier(AvBarStyle(theme: theme)).frame(minHeight: 44).contentShape(Capsule())
                        }.buttonStyle(.plain).padding(.bottom, 10)
                    } else {
                        bottomBar.padding(.horizontal, 14).padding(.vertical, 5)
                    }
                    if barAtTop { if !focused && !showTabs { permissionControls }; Spacer() }
                }
                .opacity(switcherVisible ? 0 : 1)
                .allowsHitTesting(!showTabs)
                .zIndex(25)
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: compactPill)
                .animation(.spring(response: 0.28, dampingFraction: 0.85), value: focused)
                .animation(.spring(response: 0.24, dampingFraction: 0.88), value: suggestions.hasAnyContent)
            }

            if showTabs {
                AvTabSwitcher(
                    vm: vm,
                    dlCount: dl.items.count,
                    safeSize: safeSize,
                    fullSize: fullScreenSize,
                    topInset: topInset,
                    switcherVisible: switcherVisible,
                    hiddenCardID: morphing ? morphTab?.id : nil,
                    onSelectTab: { tab in zoomInToTab(tab) },
                    onNewTab: { zoomInNewTab() },
                    onDuplicateTab: { tab in duplicateAndOpenTab(tab) },
                    onReopenClosed: { info in reopenClosedTab(info) },
                    onDone: { zoomInToTab(vm.activeTab) },
                    onDownloads: {
                        switcherVisible = false
                        showTabs = false
                        showDownloads = true
                    },
                    onSettings: {
                        switcherVisible = false
                        showTabs = false
                        showSettings = true
                    }
                )
                .zIndex(10)
            }
            if morphing, let t = morphTab {
                AvTabMorphCard(
                    tab: t,
                    snapshot: morphSnapshot,
                    vm: vm,
                    dlCount: dl.items.count,
                    progress: morphProgress,
                    fromRect: fullScreenRect,
                    toRect: morphTargetRect,
                    toCorner: morphTargetCorner,
                    fullSize: fullScreenSize,
                    topInset: topInset
                )
                .zIndex(20)
            }
        }
        .coordinateSpace(name: "avRoot")
        .onPreferenceChange(AvTabFramesKey.self) { frames in tabFrames = frames }
        .onAppear { captureMetrics(from: geo) }
        .onChange(of: geo.size) { _ in if !kb.isVisible { captureMetrics(from: geo) } }
        .onChange(of: kb.isVisible) { visible in if !visible { captureMetrics(from: geo) } }
        .onChange(of: geo.safeAreaInsets) { _ in if !kb.isVisible { captureMetrics(from: geo) } }
        .onChange(of: showTabs) { open in if open && !kb.isVisible { captureMetrics(from: geo) } }

        }
        .statusBarHidden(vm.activeTab.isInWebFullscreen)
        .tint(palette.accent)
        .preferredColorScheme(mode == "Auto" ? nil : (mode == "Light" ? .light : .dark))
        .sheet(isPresented: $customize) { AvCustomize() }
        .onChange(of: focused) { isOn in
            if isOn {
                suggestions.prepareZeroState(history: vm.history, favorites: vm.favorites, isPrivate: vm.isPrivate)
            } else {
                suggestions.clear()
            }
        }
        .sheet(isPresented: $showSettings) { AvSettingsSheet(vm: vm) }
        .task(id: inbox.ticket) { await deliver(inbox.ticket) }
        .sheet(isPresented: $quick, onDismiss: { let action = afterQuick; afterQuick = nil; action?() }) { quickPanel }
        .sheet(isPresented: $reader) { if let page = vm.activeTab.resident { AvReaderSheet(page: page) } }
        .sheet(isPresented: $voice) { AvVoiceSheet { query in if let url = AvSearchProvider.current.url(query) { openURL(url.absoluteString) } } }
        .sheet(isPresented: $vault, onDismiss: { savedSite = "" }) {
            NavigationStack {
                AvPasswords(site: savedSite.isEmpty ? vm.activeTab.hostKey : savedSite, page: savedSite.isEmpty ? vm.activeTab.resident : nil)
                    .navigationTitle("Passwords")
                    .toolbar { Button("Done") { vault = false } }
            }
        }
        .alert("Save or update a login?", isPresented: Binding(get: { !vm.loginSite.isEmpty }, set: { if !$0 { vm.loginSite = "" } }), presenting: vm.loginSite) { host in
            Button("Open Vault") { savedSite = host; vault = true }
            Button("Not Now", role: .cancel) {}
        } message: { host in
            Text("A sign-in form was submitted on \(host). Add a login or select an account to update it. Avenger did not read the password.")
        }
        .transaction { if lessMotion { $0.disablesAnimations = true; $0.animation = nil } }
        .sheet(isPresented: $showAddFav) { AvAddFavSheet(title: vm.activeTab.isStartPage ? "" : vm.activeTab.title, url: vm.activeTab.isStartPage ? "" : vm.activeTab.urlString) { vm.addFav($0, $1) } }
        .sheet(isPresented: $showShare) { if let u = URL(string: vm.activeTab.urlString) { AvShareSheet(items: [u]) } }
        .sheet(isPresented: $vm.showVideoPicker) { AvVideoPickerSheet(tab: vm.activeTab, dl: dl, onOpenDownloads: { showDownloads = true }) }
        .sheet(isPresented: $showDownloads) { AvFilesGate { AvDownloadsSheet(dl: dl, onOpenSource: { openURL($0) }, onToast: { vm.showToast($0) }) } }
        .sheet(item: $shotResult) { AvScreenshotPreviewSheet(shot: $0) }
        .sheet(item: $expFile) { AvExportPicker(url: $0.url) }
        .fullScreenCover(item: $playFile) { AvPlayerRouterSheet(url: $0.url, playlist: dl.videoPlaylist) }
        .sheet(item: $qlFile) { AvQuickLookSheet(url: $0.url) }
        .sheet(item: $dl.pending) { pending in AvNewTransfer(dl: dl, pending: pending) }
        .onChange(of: dl.promptSaveItem?.id) { _ in
            if let item = dl.promptSaveItem, item.exportAfter == true, !AvLock.shared.protectFiles {
                queuedExport = AvExportURL(url: dl.fileURL(for: item))
                dl.promptSaveItem = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { expFile = queuedExport; queuedExport = nil }
            }
        }
        .alert("Download Complete", isPresented: dlCompleteBinding) {
            if AvLock.shared.protectFiles {
                Button("Open Downloads") { dl.promptSaveItem = nil; showDownloads = true }
            } else if let item = dl.promptSaveItem {
                let u = dl.fileURL(for: item)
                if item.detectedType == "zip" {
                    if !dl.extracting { Button("Extract ZIP") { dl.promptSaveItem = nil; dl.extract(item); showDownloads = true } }
                } else if item.category == .video {
                    Button("Play Video") { dl.promptSaveItem = nil; showDownloads = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { playFile = AvExportURL(url: u) } }
                } else {
                    Button("Preview") { dl.promptSaveItem = nil; showDownloads = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { qlFile = AvExportURL(url: u) } }
                }
                if item.category == .image {
                    Button("Save to Photos") { dl.promptSaveItem = nil; AvPhotoSaver.save(fileURL: u) { _, m in vm.showToast(m) } }
                }
                Button("Save to Files") { dl.promptSaveItem = nil; showDownloads = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { expFile = AvExportURL(url: u) } }
                Button("Downloads") { dl.promptSaveItem = nil; showDownloads = true }
                Button("Later", role: .cancel) { dl.promptSaveItem = nil }
            }
        } message: {
            if let item = dl.promptSaveItem, !AvLock.shared.protectFiles { Text("\"\(item.title)\" finished downloading.") }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                addressPill
                if focused {
                    Button { suggestions.clear(); focused = false } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).foregroundColor(.white).avCircle(true)
                    }.accessibilityLabel("Cancel")
                }
            }
            if !focused { navigationRow }
        }
        .padding(focused ? 0 : 5)
        .frame(maxWidth: 680)
        .background {
            if !focused {
                AvDockBackdrop(theme: theme).allowsHitTesting(false)
            }
        }
    }

    private var addressPill: some View {
            HStack(spacing: 8) {
                if focused {
                    Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundColor(.white.opacity(0.75))
                    AvAddressField(
                        text: $addr,
                        isFocused: $focused,
                        onCommit: submit,
                        onTyping: { q in
                            if q.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                suggestions.prepareZeroState(history: vm.history, favorites: vm.favorites, isPrivate: vm.isPrivate)
                            } else {
                                suggestions.update(
                                    query: q,
                                    history: vm.history,
                                    favorites: vm.favorites,
                                    openTabs: vm.currentTabs,
                                    activeTabID: vm.activeTab.id,
                                    isPrivate: vm.isPrivate
                                )
                            }
                        }
                    ).frame(height: 36)
                } else {
                    if !vm.activeTab.isStartPage {
                        Button { sitePanel.toggle() } label: {
                            Image(systemName: vm.activeTab.isAdBlock ? "shield.lefthalf.filled" : "shield")
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel("Protection settings")
                    }
                    Button {
                        addr = vm.activeTab.isStartPage ? "" : vm.activeTab.urlString
                        focused = true
                    } label: {
                        HStack {
                            if vm.activeTab.isStartPage {
                                Image(systemName: vm.isPrivate ? "eyeglasses" : "magnifyingglass").foregroundColor(palette.onBar)
                                Text(vm.isPrivate ? "Private search" : "Search or enter URL")
                                Spacer()
                            } else {
                                Spacer(minLength: 0)
                                if vm.isPrivate { Image(systemName: "eyeglasses") }
                                Text(vm.activeTab.displayHost.isEmpty ? vm.activeTab.urlString : vm.activeTab.displayHost)
                                    .font(.subheadline.weight(.medium))
                                Spacer(minLength: 0)
                            }
                        }.lineLimit(1).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
            if vm.activeTab.isStartPage {
                Button { voice = true } label: { Image(systemName: "mic.fill").frame(width: 44,height: 44) }.accessibilityLabel("Voice Search")
            }
                    if !vm.activeTab.isStartPage {
                        Button {
                            if vm.activeTab.isLoading { vm.activeTab.webView.stopLoading() }
                            else { vm.activeTab.webView.reload() }
                        } label: {
                            Image(systemName: vm.activeTab.isLoading ? "xmark" : "arrow.clockwise")
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel(vm.activeTab.isLoading ? "Stop loading" : "Reload")
                    }
                }
            }
            .foregroundColor(ink).buttonStyle(.plain)
            .padding(.horizontal, focused || vm.activeTab.isStartPage ? 16 : 4).frame(height: 44)
            .background {
                Capsule().fill(focused ? Color(white: 0.09) : ink.opacity(0.09))
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if vm.activeTab.isLoading && !vm.activeTab.isStartPage {
                    ProgressView(value: vm.activeTab.estimatedProgress).progressViewStyle(.linear)
                        .tint(palette.onBar).padding(.horizontal, 18).allowsHitTesting(false)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: vm.activeTab.estimatedProgress)
                }
            }
            .offset(x: barDragX)
            .contentShape(Capsule())
            .simultaneousGesture(
                DragGesture(minimumDistance: 18, coordinateSpace: .local)
                    .onChanged { val in
                        guard !focused else { return }
                        if abs(val.translation.width) > abs(val.translation.height) * 1.3 && vm.currentTabs.count > 1 {
                            barDragX = val.translation.width * 0.42
                        }
                    }
                    .onEnded { val in
                        guard !focused else { return }
                        let dx = val.translation.width
                        let dy = val.translation.height
                        if (barAtTop ? dy > 36 : dy < -36) && abs(dy) > abs(dx) * 1.4 {
                            barDragX = 0
                            openTabSwitcher()
                        } else if abs(dx) > 56 && abs(dx) > abs(dy) * 1.3 && vm.currentTabs.count > 1 {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) { barDragX = 0 }
                            switchAdjacentTab(step: dx < 0 ? 1 : -1)
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) { barDragX = 0 }
                        }
                    }
            )
    }

    @AppStorage("bar.order") private var barOrder = AvToolbar.standard
    private var navigationRow: some View {
        HStack(spacing: 0) {
            ForEach(AvToolbar.names(barOrder), id: \.self) { slot in
                buttonForSlot(slot)
            }
        }
        .font(.system(size: 18, weight: .medium)).foregroundColor(ink).tint(ink)
        .frame(height: 44)
    }
    @ViewBuilder private func buttonForSlot(_ slot: String) -> some View {
        switch slot {
        case "Back":
            Button { vm.activeTab.goBackOrHome() } label: {
                Image(systemName: "chevron.left")
                    .opacity(vm.activeTab.isStartPage ? 0.32 : 1)
                    .avDockTarget()
            }
            .disabled(vm.activeTab.isStartPage).accessibilityLabel("Back").contextMenu { travel(true) }

case "Forward":
                        Button { vm.activeTab.webView.goForward() } label: {
                Image(systemName: "chevron.right")
                    .opacity(vm.activeTab.canGoForward ? 1 : 0.32)
                    .avDockTarget()
            }
            .disabled(!vm.activeTab.canGoForward).accessibilityLabel("Forward").contextMenu { travel(false) }

            case "Shortcut":
            Button(action: centerTap) {
                Image(systemName: centerIcon)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(palette.onBar)
                    .frame(width: 38, height: 36)
                    .background { Circle().fill(palette.onBar.opacity(0.18)).allowsHitTesting(false) }
                    .avDockTarget()
            }.accessibilityLabel(shortcut == "Automatic" ? (vm.activeTab.isStartPage ? "New tab" : "Share") : shortcut)

            case "Tabs":
            Button { openTabSwitcher() } label: {
                Text(String(vm.currentTabs.count)).font(.caption.bold()).minimumScaleFactor(0.6)
                    .frame(width: 23, height: 22)
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(lineWidth: 1.7).allowsHitTesting(false) }
                    .avDockTarget()
            }.accessibilityLabel("Tabs, \(vm.currentTabs.count)")
            default:
            if vm.activeTab.isStartPage { pageMenu.frame(maxWidth: .infinity, minHeight: 44) }
            else { Button { quick = true } label: { Image(systemName: "ellipsis").avDockTarget() }.accessibilityLabel("More options") }
        }
    }

    private var pageMenu: some View {
        Menu {
            Button { customize = true } label: { Label("Customize", systemImage: "slider.horizontal.3") }
            if vm.activeTab.isStartPage {
                Button { showSettings = true } label: { Label("Browser Settings", systemImage: "gearshape") }
                Button { showDownloads = true } label: { Label("Downloads", systemImage: "folder") }
                Button { showAddFav = true } label: { Label("Add Favorite", systemImage: "star") }
            } else {
            if let page = vm.activeTab.resident {
                    Button { page.findInteraction?.presentFindNavigator(showingReplace: false) } label: { Label("Find on Page", systemImage: "magnifyingglass") }
                    Menu("Page Zoom") {
                        ForEach([75, 90, 100, 110, 125, 150, 200], id: \.self) { percent in
                            Button("\(percent)%") { page.pageZoom = CGFloat(percent) / 100 }
                        }
                    }
                }
                Section("Capture & Download") {
                Button { takeFullScreenshot() } label: { Label("Full-Page Screenshot", systemImage: "camera.viewfinder") }
                Button { vm.activeTab.downloadCurrentPageFile() } label: { Label("Download Current File", systemImage: "arrow.down.doc") }
                Button { vm.activeTab.enterFullscreen() } label: { Label("Full-Screen Video", systemImage: "arrow.up.left.and.arrow.down.right") }
                Button { showDownloads = true } label: { Label(dl.activeCount > 0 ? "Downloads (\(dl.activeCount) active)" : "Downloads", systemImage: "folder.fill") }
            }
            Section(vm.isMobileMode ? "Mode: Mobile" : "Mode: Desktop Safari") {
                Toggle(isOn: $vm.isMobileMode) { Label("Mobile Mode", systemImage: "iphone") }
                Toggle(isOn: $vm.adaptiveDark) { Label("Adaptive Dark Mode", systemImage: "circle.lefthalf.filled") }
                Toggle(isOn: $vm.downloadPDFs) { Label("Download PDFs", systemImage: "doc.fill") }
            }
            Section("Protection") {
                Toggle(isOn: $vm.adBlocker) { Label("Ad Blocker", systemImage: "shield.lefthalf.filled") }
                AvPopupPicker(vm: vm)
                Button { showSettings = true } label: { Label("Browser Settings", systemImage: "gearshape") }
            }
            Divider()
            if let u = URL(string: vm.activeTab.urlString) {
                Button { UIApplication.shared.open(u) } label: { Label("Open in Safari", systemImage: "safari") }
            }
            Button { vm.activeTab.goHome(); vm.startSection = .favorites } label: { Label("Start Page / Home", systemImage: "house") }
            if vm.activeTab.canGoForward { Button { vm.activeTab.webView.goForward() } label: { Label("Forward", systemImage: "chevron.right") } }
            Button { showAddFav = true } label: { Label("Add to Favorites", systemImage: "star") }
            Button { vm.addRead(vm.activeTab.title, vm.activeTab.urlString) } label: { Label("Add to Reading List", systemImage: "eyeglasses") }
            Button { vm.activeTab.goHome(); vm.startSection = .history } label: { Label("History", systemImage: "clock") }
            Button { showShare = true } label: { Label("Share", systemImage: "square.and.arrow.up") }
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).accessibilityLabel("More options")
                if dl.activeCount > 0 { Circle().fill(.blue).frame(width: 7, height: 7).offset(x: 1, y: 2) }
                else if vm.adBlocker { Circle().fill(.green).frame(width: 6, height: 6).offset(x: 1, y: 2) }
            }.avDockTarget()
        }
    }

    private func takeFullScreenshot() {
        guard !isCapturing else { return }
        isCapturing = true
        vm.activeTab.captureFullPageScreenshot { res in
            isCapturing = false
            if let r = res { shotResult = r } else { vm.showToast("Screenshot failed") }
        }
    }
    private func openURL(_ u: String) {
        suggestions.clear()
        focused = false
        vm.activeTab.loadInput(u)
    }

    private func submit() {
        let q = addr.trimmingCharacters(in: .whitespacesAndNewlines)
        suggestions.clear()
        focused = false
        if !q.isEmpty { vm.activeTab.loadInput(q) }
    }

    private func pickSuggestion(_ item: AvAddressSuggestion) {
        avHaptic(.light)
        suggestions.clear()
        focused = false
        if item.kind == .switchToTab,
           let tid = item.tabID,
           let targetTab = vm.currentTabs.first(where: { $0.id == tid }) {
            vm.select(targetTab)
            addr = targetTab.urlString
            return
        }
        addr = item.fillText
        vm.activeTab.loadInput(item.target)
    }

    private func deleteSuggestionHistory(_ item: AvAddressSuggestion) {
        avHaptic(.medium)
        let ids = Set(item.historyIDs)
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            vm.history.removeAll { ids.contains($0.id) }
            suggestions.removeLocalItem(id: item.id)
        }
    }

    private func handlePasteAction() {
        avHaptic(.light)
        guard let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            suggestions.clear()
            focused = false
            return
        }
        suggestions.clear()
        focused = false
        addr = raw
        vm.activeTab.loadInput(raw)
    }

    private var fullScreenSize: CGSize {
        CGSize(width: safeSize.width, height: safeSize.height + topInset + botInset)
    }

    private var fullScreenRect: CGRect {
        CGRect(x: 0, y: -topInset, width: fullScreenSize.width, height: fullScreenSize.height)
    }

    private func captureMetrics(from geo: GeometryProxy) {
        if geo.size.width > 50 && geo.size.height > 100 {
            safeSize = geo.size
        }
        topInset = geo.safeAreaInsets.top
        botInset = geo.safeAreaInsets.bottom
    }

    private func switchAdjacentTab(step: Int) {
        let list = vm.currentTabs
        guard list.count > 1, let idx = list.firstIndex(where: { $0.id == vm.activeTab.id }) else { return }
        let next = (idx + step + list.count) % list.count
        avHaptic(.light)
        withAnimation(.easeInOut(duration: 0.18)) {
            vm.select(list[next])
            addr = list[next].urlString
        }
    }

    private func openTabSwitcher() {
        guard !isTransitioning else { return }
        isTransitioning = true
        focused = false
        suggestions.clear()
        avHaptic(.light)
        let active = vm.activeTab

        let beginZoom: (UIImage?) -> Void = { snap in
            if let snap = snap { active.snapshot = snap }
            morphTab = active
            morphSnapshot = snap ?? active.snapshot
            morphTargetRect = tabFrames[active.id] ?? fallbackCardRect(for: active)
            morphTargetCorner = (vm.currentTabs.count == 1) ? 28 : 22
            morphProgress = 0
            morphing = true
            switcherVisible = false
            showTabs = true

            DispatchQueue.main.async {
                if let measured = tabFrames[active.id] {
                    morphTargetRect = measured
                }
                withAnimation(.spring(response: 0.39, dampingFraction: 0.89)) {
                    switcherVisible = true
                    morphProgress = 1
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                    morphing = false
                    morphTab = nil
                    morphSnapshot = nil
                    isTransitioning = false
                }
            }
        }

        if active.isStartPage {
            let img = avRenderStartPageSnapshot(
                vm: vm,
                dlCount: dl.items.count,
                fullSize: fullScreenSize,
                topInset: topInset
            )
            beginZoom(img)
        } else {
            if let preview = active.snapshot {
                beginZoom(preview)
                active.captureTabSnapshot()
            } else {
                active.captureTabSnapshot { beginZoom(active.snapshot) }
            }
        }
    }

    private func zoomInToTab(_ tab: AvTab) {
        guard !isTransitioning else { return }
        isTransitioning = true
        avHaptic(.light)
        if tab.isStartPage {
            tab.snapshot = avRenderStartPageSnapshot(
                vm: vm,
                dlCount: dl.items.count,
                fullSize: fullScreenSize,
                topInset: topInset
            )
        }
        let start = tabFrames[tab.id] ?? fallbackCardRect(for: tab)
        morphTargetCorner = (vm.currentTabs.count == 1) ? 28 : 22
        vm.select(tab)
        morphTab = tab
        morphSnapshot = tab.snapshot
        morphTargetRect = start
        morphProgress = 1
        morphing = true
        withAnimation(.spring(response: 0.36, dampingFraction: 0.90)) {
            switcherVisible = false
            morphProgress = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.39) {
            showTabs = false
            morphing = false
            morphTab = nil
            morphSnapshot = nil
            isTransitioning = false
        }
    }

    private func zoomInNewTab() {
        let nt = vm.newTab()
        let start = CGRect(
            x: fullScreenSize.width / 2 - 58,
            y: max(120, safeSize.height - 190),
            width: 116,
            height: 150
        )
        zoomInFreshTab(nt, from: start)
    }

    private func duplicateAndOpenTab(_ source: AvTab) {
        let start = tabFrames[source.id] ?? fallbackCardRect(for: source)
        let copy = vm.duplicate(source)
        zoomInFreshTab(copy, from: start)
    }

    private func reopenClosedTab(_ info: AvClosedTabSnapshot) {
        guard !vm.isPrivate, !info.isPrivate else { return }
        vm.recentlyClosed.removeAll { $0.id == info.id }
        let restored = vm.newTab(info.isPrivate)
        if !info.isStartPage && !info.url.isEmpty {
            restored.loadInput(info.url)
        }
        let start = CGRect(
            x: fullScreenSize.width / 2 - 58,
            y: max(120, safeSize.height - 190),
            width: 116,
            height: 150
        )
        zoomInFreshTab(restored, from: start)
    }

    private func zoomInFreshTab(_ tab: AvTab, from startRect: CGRect) {
        guard !isTransitioning else { return }
        isTransitioning = true
        avHaptic(.light)
        if tab.isStartPage {
            tab.snapshot = avRenderStartPageSnapshot(
                vm: vm,
                dlCount: dl.items.count,
                fullSize: fullScreenSize,
                topInset: topInset
            )
        }
        morphTab = tab
        morphSnapshot = tab.snapshot
        morphTargetRect = startRect
        morphTargetCorner = 24
        morphProgress = 1
        morphing = true
        withAnimation(.spring(response: 0.37, dampingFraction: 0.89)) {
            switcherVisible = false
            morphProgress = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) {
            showTabs = false
            morphing = false
            morphTab = nil
            morphSnapshot = nil
            isTransitioning = false
        }
    }

    private func fallbackCardRect(for tab: AvTab) -> CGRect {
        let list = vm.currentTabs
        if list.count <= 1 {
            let sz = avSingleCardSize(safeSize: safeSize, fullSize: fullScreenSize)
            let x = (safeSize.width - sz.width) / 2
            let y = 64 + max(10, (safeSize.height - 140 - sz.height - 32) / 2)
            return CGRect(x: x, y: y, width: sz.width, height: sz.height)
        }
        let idx = list.firstIndex(where: { $0.id == tab.id }) ?? 0
        let col = CGFloat(idx % 2)
        let row = CGFloat(idx / 2)
        let pad: CGFloat = 18
        let gap: CGFloat = 16
        let w = max(120, (safeSize.width - pad * 2 - gap) / 2)
        let h: CGFloat = 248
        let y = min(max(82, 82 + row * (h + 50)), max(82, safeSize.height - h - 110))
        return CGRect(x: pad + col * (w + gap), y: y, width: w, height: h)
    }
}

private protocol AvLibraryEntry: Identifiable where ID == UUID {
    var title: String { get }
    var url: String { get }
    var timestamp: Date? { get }
}

extension AvFavorite: AvLibraryEntry { var timestamp: Date? { nil } }
extension AvHistoryEntry: AvLibraryEntry { var timestamp: Date? { date } }
extension AvReadingItem: AvLibraryEntry { var timestamp: Date? { addedDate } }

private struct AvLibraryList<Entry: AvLibraryEntry>: View {
    let title: String
    let items: [Entry]
    let emptyText: String
    let onOpen: (String) -> Void
    let onRemove: (UUID) -> Void
    var onAdd: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil
    @State private var search = ""
    @State private var confirming = false

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? items : items.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title2.bold())
                Text(String(matches.count)).font(.subheadline.monospacedDigit()).opacity(0.8)
                Spacer()
                if let onAdd {
                    Button(action: onAdd) { Label("Add", systemImage: "plus") }
                        .padding(.horizontal, 14).frame(minHeight: 44).avCapsule()
                }
                if let onClear, !items.isEmpty {
                    Button("Clear All") { confirming = true }
                        .padding(.horizontal, 14).frame(minHeight: 44).avCapsule(true)
                        .confirmationDialog("Clear all browsing history?", isPresented: $confirming, titleVisibility: .visible) {
                            Button("Clear All History", role: .destructive, action: onClear)
                            Button("Cancel", role: .cancel) {}
                        }
                }
            }
            HStack {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField("Search \(title)", text: $search, prompt: Text("Search \(title)").foregroundColor(.white.opacity(0.75)))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel("Clear search")
                }
            }
            .padding(.leading, 16).padding(.trailing, 6).frame(minHeight: 46).avCapsule(true)

            LazyVStack(spacing: 0) {
                if matches.isEmpty {
                    Text(query.isEmpty ? emptyText : "No matching pages")
                        .font(.subheadline).padding(.vertical, 24).frame(maxWidth: .infinity)
                }
                ForEach(matches) { item in
                    row(item)
                    if item.id != matches.last?.id { Divider().overlay(Color.white.opacity(0.16)) }
                }
            }
            .padding(.horizontal, 14)
            .background(Color.black.opacity(0.36), in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.16)))
        }
        .foregroundColor(.white)
        .buttonStyle(.plain)
    }

    private func row(_ item: Entry) -> some View {
        HStack(spacing: 4) {
            Button { onOpen(item.url) } label: {
                HStack(spacing: 12) {
                    if let favorite = item as? AvFavorite {
                        AvFavTile(item: favorite, size: 36)
                    } else {
                        Image(systemName: item is AvHistoryEntry ? "clock" : "eyeglasses")
                            .frame(width: 36, height: 36).background(Color.white.opacity(0.12), in: Circle())
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.subheadline.bold()).lineLimit(2)
                        Text(item.url).font(.caption).opacity(0.8).lineLimit(1).truncationMode(.middle)
                        if let date = item.timestamp {
                            Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).opacity(0.75)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 12).contentShape(Rectangle())
            }
            Button(role: .destructive) { onRemove(item.id) } label: {
                Image(systemName: "trash").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Remove \(item.title)")
        }
    }
}

private struct AvTransferStats: View {
    var palette = AvPalette()
    let items: [AvDownloadItem]
    @State private var samples: [Double] = []
    @State private var storage = ""
    private var speed: Double {
        items.filter { $0.status == .downloading }.reduce(0) { $0 + max(0, $1.speedBytesPerSec) }
    }
    private func sample() {
        samples = Array((samples + [speed]).suffix(36))
        if let disk = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
           let free = disk[.systemFreeSize] as? NSNumber { storage = avFmtBytes(free.int64Value) + " available" }
    }
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(avFmtBytes(Int64(speed)) + "/s").font(.title2.bold().monospacedDigit())
                Text("\(items.filter { $0.status == .downloading }.count) active · \(items.filter { $0.status == .queued }.count) queued")
                Text(storage).foregroundColor(.secondary)
            }.font(.caption)
            Spacer()
            Canvas { context, size in
                var line = Path()
                let peak = max(1, samples.max() ?? 1)
                for (index, value) in samples.enumerated() {
                    let point = CGPoint(x: size.width * CGFloat(index) / CGFloat(max(1, samples.count - 1)),
                                        y: size.height * CGFloat(1 - value / peak))
                    if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                context.stroke(line, with: .color(palette.accent), lineWidth: 2.5)
            }.frame(maxWidth: 150).frame(height: 44)
        }
        .onAppear { sample() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in sample() }
    }
}

private struct AvVideoThumb: View {
    let url: URL
    @State private var frameImage: UIImage?
    @State private var duration = ""
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.secondary.opacity(0.15).overlay(Image(systemName: "film"))
            if let frameImage { Image(uiImage: frameImage).resizable().scaledToFill() }
            if !duration.isEmpty { Text(duration).font(.caption2.bold()).foregroundColor(.white).padding(3).background(.black.opacity(0.7)) }
        }.frame(width: 80, height: 54).clipShape(RoundedRectangle(cornerRadius: 9))
        .task(id: url) {
            let asset = AVURLAsset(url: url)
            if let length = try? await asset.load(.duration) { duration = avFmtDur(length.seconds) }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 240, height: 160)
            if let result = try? await generator.image(at: .zero), !Task.isCancelled {
                frameImage = UIImage(cgImage: result.image)
            }
        }
    }
}


private enum AvSignature {
    static func extensionForFile(_ url: URL) -> String? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 1024), bytes.count >= 12 else { return nil }
        let head = String(decoding: bytes.prefix(256), as: UTF8.self).lowercased()
        if bytes.starts(with: [0x50,0x4b,3,4]) || bytes.starts(with: [0x50,0x4b,5,6]) { return "zip" }
        if bytes.starts(with: [0x1a,0x45,0xdf,0xa3]) {
            return head.contains("webm") ? "webm" : "mkv"
        }
        if head.hasPrefix("riff"), bytes[8..<12].elementsEqual("AVI ".utf8) { return "avi" }
        if head.hasPrefix("flv") { return "flv" }
        if bytes[4..<8].elementsEqual("ftyp".utf8) {
            let brand = String(decoding: bytes[8..<12], as: UTF8.self).lowercased()
            if ["isom","iso2","mp41","mp42","avc1","qt  ","m4v ","iso6"].contains(brand),
               !["mp3","m4a","m4b","aac","heic","avif"].contains(url.pathExtension.lowercased()) { return "mp4" }
        }
        return nil
    }

    static func unpack(_ url: URL, into scratch: URL, available: Int64) throws -> [(URL,String)] {
        let archive = try ZIPFoundation.Archive(url: url, accessMode: .read)
        let fm = FileManager.default
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        var budget = min(Int64(8_589_934_592), max(0, available - 67_108_864))
        var result: [(URL,String)] = []
        for (index, entry) in archive.enumerated() {
            guard index < 500 else { throw AvDLError.bad("Too many archive entries.") }
            if entry.type == .directory { continue }
            guard entry.type == .file, !entry.path.hasPrefix("/"), !entry.path.contains("\\"),
                  !entry.path.split(separator: "/").contains("..") else { throw AvDLError.bad("Unsafe archive entry.") }
            let leaf = (entry.path as NSString).lastPathComponent
            if leaf.hasPrefix(".") || entry.path.hasPrefix("__MACOSX/") { continue }
            guard entry.uncompressedSize <= UInt64(budget) else { throw AvDLError.bad("Insufficient space or ZIP exceeds the 8 GB extraction limit.") }
            let temp = scratch.appendingPathComponent(UUID().uuidString)
            try Data().write(to: temp, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: temp)
            defer { try? handle.close() }
            var written: UInt64 = 0
            let crc = try archive.extract(entry, bufferSize: 65536) { data in
                written += UInt64(data.count)
                budget -= Int64(data.count)
                guard budget >= 0, written <= entry.uncompressedSize else { throw AvDLError.bad("Invalid entry size.") }
                try handle.write(contentsOf: data)
            }
            guard written == entry.uncompressedSize, crc == entry.checksum else { throw AvDLError.bad("ZIP integrity check failed.") }
            result.append((temp, AvFile.sanitize(leaf)))
        }
        guard !result.isEmpty else { throw AvDLError.bad("No regular files found.") }
        return result
    }
}

final class AvDestinationAnswer {
    private var callback: ((AvChoice?) -> Void)?
    init(_ callback: @escaping (AvChoice?) -> Void) { self.callback = callback }
    func finish(_ value: AvChoice?) {
        let action = callback
        callback = nil
        action?(value)
    }
    deinit { callback?(nil) }
}

private enum AvNetworkScope {
    @TaskLocal static var restrictCellular: Bool = false
}
struct AvChoice {
    var folder: Data? = nil
    var wifi = false
    var export = false
    let name: String
    let replace: UUID?
    let extract: Bool
    func apply(_ item: inout AvDownloadItem) {
        item.replacing = replace
        item.replaceName = replace == nil ? nil : name
        item.extractWhenDone = extract
        item.wifiRequired = wifi
        item.exportAfter = export
        item.folderBookmark = folder
    }
}

private struct AvNewTransfer: View {
    @State private var requireWiFi = false
    @State private var exportAfter = false
    @State private var folder: Data?
    @State private var destination = ""
    @State private var pickingFolder = false
    @State private var folderError = false

    private var folderControl: some View {
        VStack(alignment: .leading) {
            Button(destination.isEmpty ? "Also copy to a folder…" : "Copy to " + destination) { pickingFolder = true }
            if folder != nil {
                Text("A copy outside Avenger is not protected by App Lock.").font(.caption)
                Button("Remove folder") { folder = nil; destination = "" }
            }
        }.buttonStyle(.borderless)
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            do {
                let url = try result.get()
                guard url.startAccessingSecurityScopedResource() else { folderError = true; return }
                defer { url.stopAccessingSecurityScopedResource() }
                folder = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                destination = url.lastPathComponent
            } catch { folderError = true }
        }.alert("Folder unavailable. Choose a different folder.", isPresented: $folderError) { Button("OK") {} }
    }
    var palette = AvPalette()
    @ObservedObject var dl: AvDownloadManager
    @Environment(\.dismiss) private var dismiss
    var pending: AvPendingDownload? = nil
    var videos: [AvDetectedVideo] = []
    var origin: WKWebView? = nil
    var started: (() -> Void)? = nil
    @State private var selected = 0
    @State private var address = ""
    @State private var name = ""
    @State private var duplicate = false
    @State private var extract = false
    @State private var thumbnail: UIImage?
    @State private var sent = false
    @FocusState private var renaming: Bool

    private var video: AvDetectedVideo? { videos.indices.contains(selected) ? videos[selected] : nil }
    private var manual: Bool { pending == nil && videos.isEmpty }
    private var target: URL? {
        if let video { return URL(string: video.url) }
        if let pending { return pending.url }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https","http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }
    private var suggested: String {
        if let video {
            let ext = ["MKV","WEBM","AVI","FLV","WMV"].contains(video.format.uppercased()) ? video.format.lowercased() : "mp4"
            let title = AvFile.sanitize(video.title.isEmpty ? "Video" : video.title)
            return (AvFile.vidExts.contains((title as NSString).pathExtension.lowercased()) ? (title as NSString).deletingPathExtension : title) + "." + ext
        }
        return AvFile.sanitize(pending?.filename ?? target?.lastPathComponent ?? "Download")
    }
    private var ext: String { (suggested as NSString).pathExtension }
    private var original: String { (suggested as NSString).deletingPathExtension }
    private var filename: String {
        var stem = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ext.isEmpty {
            while stem.lowercased().hasSuffix("." + ext.lowercased()) { stem.removeLast(ext.count + 1) }
        }
        guard !stem.isEmpty, !stem.hasPrefix("."), !stem.hasSuffix("."), stem == AvFile.sanitize(stem) else { return "" }
        let full = stem + (ext.isEmpty ? "" : "." + ext)
        return full == AvFile.sanitize(full) ? full : ""
    }
    private var category: AvCategory { video != nil ? .video : pending?.category ?? AvFile.category(filename: suggested, mime: nil) }
    private var bytes: Int64 { video?.estimatedBytes ?? pending?.expectedBytes ?? 0 }
    private var photos: Bool { pending?.photos == true }
    private var existing: AvDownloadItem? {
        dl.items.first { $0.localFileName == filename && $0.status == .completed && FileManager.default.fileExists(atPath: dl.fileURL(for: $0).path) }
    }
    private var compact: Bool { ["pdf","jpg","jpeg","png","webp","heic","gif"].contains(ext.lowercased()) }
    private var host: String { target?.host ?? URL(string: pending?.referer ?? "")?.host ?? "Current page" }
    private var size: String { bytes > 0 ? (video == nil ? "" : "≈ ") + avFmtBytes(bytes) : "Unknown size" }
    private var insufficient: Bool { dl.freeBytes >= 0 && bytes > dl.freeBytes }
    private var icon: String {
        if category == .video { return "video.fill" }
        if category == .image { return "photo.fill" }
        if ["zip","7z","rar"].contains(ext.lowercased()) { return "archivebox.fill" }
        if ["mp3","wav","m4a","aac","flac"].contains(ext.lowercased()) { return "music.note" }
        return "doc.fill"
    }
    private func start(replace: UUID? = nil) {
        guard !sent, let url = target, !filename.isEmpty, !insufficient else { return }
        var choice = AvChoice(name: filename, replace: replace, extract: extract)
        choice.wifi = requireWiFi
        choice.export = exportAfter
        choice.folder = exportAfter || photos ? nil : folder
        sent = true
        if let answer = pending?.answer {
            answer.finish(choice)
        } else if let video, let origin {
            dl.startVideo(video, webView: origin, choice: choice)
        } else {
            dl.startGeneric(url: url, referer: pending?.referer ?? "", filename: filename, mime: pending?.mimeType,
                            expectedBytes: bytes, category: category,
                            store: pending?.store ?? dl.activeWebView?.configuration.websiteDataStore ?? .nonPersistent(), choice: choice)
        }
        dismiss()
        started?()
    }
    private func request() {
        renaming = false
        if !photos && (dl.reservedName(filename) != filename || dl.items.contains(where: { !$0.sourceURL.isEmpty && $0.sourceURL == target?.absoluteString })) {
            duplicate = true
        } else { start() }
    }
    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("File name").font(.subheadline.bold())
                Spacer()
                Button("Reset") { name = original }.font(.footnote)
            }
            HStack {
                TextField("File name", text: $name).focused($renaming)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.done).onSubmit { renaming = false }
                if !name.isEmpty {
                    Button { name = ""; renaming = true } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(.secondary).accessibilityLabel("Clear name")
                }
                if !ext.isEmpty {
                    Label("." + ext, systemImage: "lock.fill").font(.caption.bold())
                        .padding(7).background(.thinMaterial, in: Capsule())
                }
            }.padding(10).background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(palette.accent, lineWidth: 1.5))
            if filename.isEmpty { Text("Enter a shorter, valid name without path separators.").font(.caption).foregroundColor(.orange) }
        }
    }
    @ViewBuilder private var details: some View {
        if target != nil || manual {
            VStack(spacing: 10) {
                if let video {
                    if videos.count > 1 {
                        Picker("Quality", selection: $selected) {
                            ForEach(videos.indices, id: \.self) { i in
                                Text(videos[i].qualityLabel + (videos[i].targetCompressHeight == nil ? "" : " · Compress")).tag(i)
                            }
                        }
                    } else { LabeledContent("Quality", value: video.qualityLabel) }
                    if video.durationSeconds > 0 && video.durationSeconds < 864000 { LabeledContent("Duration", value: avFmtDur(video.durationSeconds)) }
                }
                LabeledContent("From", value: host)
                if !photos {
                    Picker("Save to", selection: $exportAfter) {
                        Text("Avenger Downloads").tag(false)
                        Text("Also choose in Files when done").tag(true)
                    }
                    if !exportAfter { folderControl }
                        if pending?.answer == nil && !dl.wifiOnly {
                        Toggle("Wi-Fi only for this download", isOn: $requireWiFi)
                    }
                } else { LabeledContent("Save to", value: "Photos") }
                if dl.freeBytes >= 0 { LabeledContent("Available", value: avFmtBytes(dl.freeBytes)) }
                if category == .video { Label("VLC player", systemImage: "play.circle.fill").foregroundColor(.teal) }
                if ext.lowercased() == "zip" { Toggle("Extract after download", isOn: $extract) }
                if category == .software && !["zip","rar","7z","mp3","m4a","wav","flac","aac"].contains(ext.lowercased()) {
                    Label("Unrecognized file type. Check the source.", systemImage: "exclamationmark.triangle").foregroundColor(.orange)
                }
            }.font(.subheadline).padding().background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
        }
        if dl.cellular { Label("Uses mobile data", systemImage: "antenna.radiowaves.left.and.right").foregroundColor(.orange).font(.footnote) }
        if insufficient { Text("Not enough storage for this download.").foregroundColor(.red) }
    }
    private var actions: some View {
        HStack(spacing: 12) {
            Button { pending?.answer?.finish(nil); dismiss() } label: {
                Text("Cancel").frame(maxWidth: .infinity, minHeight: 48).background(Color.secondary.opacity(0.15), in: Capsule())
            }
            Button(action: request) {
                Label("Download", systemImage: "arrow.down").foregroundColor(.black)
                    .frame(maxWidth: .infinity, minHeight: 48).background(Color.mint, in: Capsule())
            }.disabled(sent || target == nil || filename.isEmpty || insufficient)
        }.buttonStyle(.plain).font(.headline).padding(.horizontal, 18).padding(.bottom, 10)
    }
    var body: some View {
        VStack(spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Image(systemName: icon).font(.title2).foregroundColor(.white).frame(width: 48, height: 48)
                            .background(ext.lowercased() == "pdf" ? Color.red : category == .video ? Color.teal : Color.blue, in: RoundedRectangle(cornerRadius: 13))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(category == .video ? "Download video?" : "Download file?").font(.title2.bold())
                            Text((ext.isEmpty ? "File" : ext.uppercased()) + " · " + size).foregroundStyle(.secondary).font(.subheadline)
                            if compact { Text(host).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if manual {
                        TextField("https://", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.URL).textFieldStyle(.roundedBorder)
                            .onChange(of: address) { _ in name = original; extract = false }
                    }
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 125)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    editor
                    details
                }.padding(18).padding(.top, 10)
            }
            actions
        }.tint(palette.accent)
        .presentationDragIndicator(.visible)
        .presentationDetents([.height(compact && thumbnail == nil && !manual ? 500 : category == .video ? 620 : 515), .large])
        .onAppear { if name.isEmpty && !manual { name = original }; preview() }
        .onDisappear { if !sent { pending?.answer?.finish(nil) } }
        .confirmationDialog("This link or filename already exists.", isPresented: $duplicate, titleVisibility: .visible) {
            Button("Keep Both") { start() }
            if let existing { Button("Replace \(existing.localFileName)", role: .destructive) { start(replace: existing.id) } }
            Button("Rename") { renaming = true }
            Button("Cancel", role: .cancel) {}
        }
    }
    private func preview() {
        guard category == .video || category == .image, let url = target, let web = origin ?? dl.activeWebView else { return }
        let script = """
        const el = [...document.querySelectorAll('video,img')].find(e => e.currentSrc === src || e.src === src);
        if (!el) return null;
        const c = document.createElement('canvas');
        c.width = 320; c.height = 180;
        c.getContext('2d').drawImage(el,0,0,320,180);
        return c.toDataURL('image/jpeg',0.7).split(',')[1];
        """
        web.callAsyncJavaScript(script, arguments: ["src": url.absoluteString], in: nil, in: .defaultClient) { result in
            if case .success(let value) = result, let encoded = value as? String,
               encoded.count < 300000, let data = Data(base64Encoded: encoded) { thumbnail = UIImage(data: data) }
        }
    }
}
