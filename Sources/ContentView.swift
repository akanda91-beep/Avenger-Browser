import SwiftUI
import UIKit
import WebKit
import AVKit
import AVFoundation
import Photos
import UniformTypeIdentifiers

// MARK: - Search Engines, History & Favorites Models

enum AvSearchEngine: String, CaseIterable, Identifiable, Codable {
    case google = "Google"
    case duckduckgo = "DuckDuckGo"
    case bing = "Bing"
    case brave = "Brave"
    case yahoo = "Yahoo"
    case ecosia = "Ecosia"

    var id: String { rawValue }

    var homeURLString: String {
        switch self {
        case .google: return "https://www.google.com"
        case .duckduckgo: return "https://duckduckgo.com"
        case .bing: return "https://www.bing.com"
        case .brave: return "https://search.brave.com"
        case .yahoo: return "https://search.yahoo.com"
        case .ecosia: return "https://www.ecosia.org"
        }
    }

    func searchURL(for query: String) -> URL? {
        let base: String
        let key: String
        switch self {
        case .google:
            base = "https://www.google.com/search"
            key = "q"
        case .duckduckgo:
            base = "https://duckduckgo.com/"
            key = "q"
        case .bing:
            base = "https://www.bing.com/search"
            key = "q"
        case .brave:
            base = "https://search.brave.com/search"
            key = "q"
        case .yahoo:
            base = "https://search.yahoo.com/search"
            key = "p"
        case .ecosia:
            base = "https://www.ecosia.org/search"
            key = "q"
        }
        var components = URLComponents(string: base)
        components?.queryItems = [URLQueryItem(name: key, value: query)]
        return components?.url
    }
}

struct AvHistoryEntry: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var visitedAt: Date

    init(id: UUID = UUID(), title: String, urlString: String, visitedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.visitedAt = visitedAt
    }
}

struct AvFavoriteEntry: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var addedAt: Date

    init(id: UUID = UUID(), title: String, urlString: String, addedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.addedAt = addedAt
    }
}

// MARK: - Download Models & Formatters

enum AvDownloadCategory: String, CaseIterable, Identifiable, Codable {
    case all = "All"
    case videos = "Videos"
    case images = "Images"
    case docs = "Docs"
    case other = "Other"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .all: return "tray.fill"
        case .videos: return "film"
        case .images: return "photo"
        case .docs: return "doc.text"
        case .other: return "arrow.down.doc"
        }
    }

    static func infer(from fileName: String, mimeType: String? = nil) -> AvDownloadCategory {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let mime = mimeType?.lowercased() ?? ""

        let videoExts: Set<String> = [
            "mkv", "mp4", "mov", "m4v", "avi", "webm", "flv", "wmv", "ts", "m2ts", "ogv", "vob", "3gp"
        ]
        let imageExts: Set<String> = [
            "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "svg", "tiff"
        ]
        let docExts: Set<String> = [
            "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv", "rtf", "epub", "md"
        ]

        if videoExts.contains(ext) || mime.hasPrefix("video/") { return .videos }
        if imageExts.contains(ext) || mime.hasPrefix("image/") { return .images }
        if docExts.contains(ext) || mime == "application/pdf" || mime.hasPrefix("text/") { return .docs }
        return .other
    }
}

enum AvDownloadStatus: Equatable, Codable {
    case connecting
    case downloading
    case merging
    case compressing
    case paused
    case completed
    case failed(String)

    var isActive: Bool {
        switch self {
        case .connecting, .downloading, .merging, .compressing:
            return true
        default:
            return false
        }
    }
}

enum AvVideoQuality: String, CaseIterable, Identifiable, Codable {
    case original = "1080p - Original"
    case p720 = "720p (Compressed)"
    case p480 = "480p (Compressed)"
    case p240 = "240p (Compact)"

    var id: String { rawValue }

    var exportPreset: String? {
        switch self {
        case .original: return nil
        case .p720: return AVAssetExportPreset1280x720
        case .p480: return AVAssetExportPreset640x480
        case .p240: return AVAssetExportPresetLowQuality
        }
    }

    var shortLabel: String {
        switch self {
        case .original: return "Original"
        case .p720: return "720p"
        case .p480: return "480p"
        case .p240: return "240p"
        }
    }
}

struct AvDownloadItem: Identifiable, Codable {
    let id: UUID
    var urlString: String
    var pageURLString: String?
    var fileName: String
    var mimeType: String?
    var category: AvDownloadCategory
    var createdAt: Date
    var quality: AvVideoQuality

    var downloadedBytes: Int64
    var totalBytes: Int64
    var speedBytesPerSec: Double
    var activeConnections: Int
    var status: AvDownloadStatus

    var fileExtensionUpper: String {
        let ext = (fileName as NSString).pathExtension.uppercased()
        if !ext.isEmpty { return ext }
        switch category {
        case .videos: return "VIDEO"
        case .images: return "IMG"
        case .docs: return "DOC"
        default: return "FILE"
        }
    }

    var progressFraction: Double {
        if status == .completed || status == .merging || status == .compressing {
            return 1.0
        }
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
    }

    var percentageText: String {
        if status == .completed { return "100%" }
        if totalBytes > 0 {
            let pct = Int((progressFraction * 100.0).rounded(.down))
            return "\(min(99, max(0, pct)))%"
        }
        return downloadedBytes > 0 ? "•••" : "0%"
    }

    var isVideoFile: Bool {
        category == .videos
    }

    var isImageFile: Bool {
        category == .images
    }
}

struct AvDetectedMedia: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let title: String
    let isVideoStream: Bool
}

struct AvPlayableVideo: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

struct AvPendingDownloadPrompt: Identifiable {
    let id = UUID()
    let url: URL
    let suggestedName: String
    let mimeType: String?
    let pageURL: URL?
    let isVideo: Bool
}

struct AvSharePayload: Identifiable {
    let id = UUID()
    let url: URL
}

enum AvDownloadFormatters {
    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "d MMM yyyy 'at' h:mm a"
        return df
    }()

    static func timestamp(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    static func bytes(_ value: Int64) -> String {
        guard value > 0 else { return "0 KB" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: value)
    }

    static func speed(_ bytesPerSec: Double) -> String {
        guard bytesPerSec > 0 else { return "" }
        return "\(bytes(Int64(bytesPerSec)))/s"
    }

    static func expectedTotalBytes(from response: URLResponse?) -> Int64 {
        guard let response = response else { return -1 }
        if response.expectedContentLength > 0 {
            return response.expectedContentLength
        }
        guard let http = response as? HTTPURLResponse else { return -1 }

        if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let slashIdx = contentRange.lastIndex(of: "/") {
            let totalPart = contentRange[contentRange.index(after: slashIdx)...]
                .trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalPart), total > 0 {
                return total
            }
        }

        if let contentLength = http.value(forHTTPHeaderField: "Content-Length"),
           let total = Int64(contentLength.trimmingCharacters(in: .whitespaces)),
           total > 0 {
            return total
        }

        return -1
    }

    static func statusLeftText(for item: AvDownloadItem) -> String {
        switch item.status {
        case .connecting:
            return item.downloadedBytes > 0 ? "Resuming..." : "Connecting..."
        case .downloading:
            return "Downloading..."
        case .merging:
            return "Merging segments..."
        case .compressing:
            return "Compressing \(item.quality.shortLabel)..."
        case .paused:
            return "Paused"
        case .completed:
            return "Completed"
        case .failed(let msg):
            return msg
        }
    }

    static func statusRightText(for item: AvDownloadItem) -> String {
        let sizePart: String = {
            if item.totalBytes > 0 {
                return "\(bytes(item.downloadedBytes)) / \(bytes(item.totalBytes))"
            } else if item.downloadedBytes > 0 {
                return bytes(item.downloadedBytes)
            } else {
                return ""
            }
        }()

        switch item.status {
        case .connecting:
            if item.downloadedBytes > 0 {
                return sizePart
            }
            return "Connecting..."
        case .downloading:
            if item.downloadedBytes <= 0 && item.speedBytesPerSec <= 0 {
                return "Connecting..."
            }
            let speedPart = speed(item.speedBytesPerSec)
            if !sizePart.isEmpty && !speedPart.isEmpty {
                return "\(sizePart) • \(speedPart)"
            }
            return !sizePart.isEmpty ? sizePart : speedPart
        case .merging:
            return item.totalBytes > 0 ? "\(bytes(item.totalBytes)) • Finalizing..." : "Finalizing..."
        case .compressing:
            return item.quality.shortLabel
        case .paused:
            return sizePart.isEmpty ? "Paused" : sizePart
        case .completed:
            let finalSize = item.totalBytes > 0 ? item.totalBytes : item.downloadedBytes
            return finalSize > 0 ? bytes(finalSize) : "Done"
        case .failed:
            return sizePart.isEmpty ? "Error" : sizePart
        }
    }

    static func sanitizeFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = cleaned.replacingOccurrences(of: "  ", with: " ")
        return compact.isEmpty ? "download_\(Int(Date().timeIntervalSince1970))" : String(compact.prefix(120))
    }

    static func extractFileName(from http: HTTPURLResponse?, url: URL) -> String {
        if let cd = http?.value(forHTTPHeaderField: "Content-Disposition") {
            if let range = cd.range(of: "filename*=", options: .caseInsensitive) {
                let raw = cd[range.upperBound...].split(separator: ";").first.map(String.init) ?? ""
                let stripped = raw.replacingOccurrences(of: "UTF-8''", with: "", options: .caseInsensitive)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if let decoded = stripped.removingPercentEncoding, !decoded.isEmpty {
                    return ensureExtension(sanitizeFileName(decoded), mimeType: http?.mimeType)
                }
            }
            if let range = cd.range(of: "filename=", options: .caseInsensitive) {
                let raw = cd[range.upperBound...].split(separator: ";").first.map(String.init) ?? ""
                let stripped = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !stripped.isEmpty {
                    return ensureExtension(sanitizeFileName(stripped), mimeType: http?.mimeType)
                }
            }
        }

        let candidate = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        let sanitized = sanitizeFileName(candidate)
        return ensureExtension(sanitized, mimeType: http?.mimeType)
    }

    static func ensureExtension(_ name: String, mimeType: String?) -> String {
        let currentExt = (name as NSString).pathExtension
        if !currentExt.isEmpty && currentExt.count <= 6 { return name }
        guard let mime = mimeType?.lowercased().split(separator: ";").first.map(String.init) else {
            return name
        }
        let extMap: [String: String] = [
            "video/x-matroska": "mkv",
            "video/mp4": "mp4",
            "video/webm": "webm",
            "video/quicktime": "mov",
            "video/x-msvideo": "avi",
            "video/x-flv": "flv",
            "image/jpeg": "jpg",
            "image/png": "png",
            "image/webp": "webp",
            "image/gif": "gif",
            "application/pdf": "pdf",
            "application/zip": "zip",
            "application/x-7z-compressed": "7z",
            "application/x-rar-compressed": "rar",
            "audio/mpeg": "mp3"
        ]
        if let mapped = extMap[mime] {
            return "\(name).\(mapped)"
        }
        return name
    }
}

// MARK: - Verification Host Helper & Content Blocker

enum AvVerificationGuard {
    static let hostSuffixes = [
        "challenges.cloudflare.com",
        "cloudflare.com",
        "hcaptcha.com",
        "recaptcha.net",
        "arkoselabs.com",
        "funcaptcha.com"
    ]

    static func isVerificationURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" {
            let raw = url.absoluteString.lowercased()
            return raw == "about:blank" || raw == "about:srcdoc"
        }
        let host = url.host?.lowercased() ?? ""
        if hostSuffixes.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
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

    static let adHostSuffixes = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "popads.net",
        "popcash.net",
        "propellerads.com",
        "exoclick.com",
        "trafficjunky.net",
        "adsterra.com",
        "juicyads.com",
        "clickadu.com",
        "hilltopads.net",
        "monetag.com",
        "profitablegatecpm.com",
        "highperformanceformat.com",
        "mgid.com",
        "taboola.com",
        "outbrain.com",
        "adnxs.com",
        "pubmatic.com",
        "rubiconproject.com",
        "openx.net",
        "criteo.com"
    ]

    static func isKnownAdURL(_ url: URL) -> Bool {
        if isVerificationURL(url) { return false }
        let host = url.host?.lowercased() ?? ""
        return adHostSuffixes.contains(where: { host == $0 || host.hasSuffix(".\($0)") })
    }
}

final class AvContentBlocker {
    static let shared = AvContentBlocker()
    private let ruleListIdentifier = "AvengerAdBlockerV2"
    private var compiledRuleList: WKContentRuleList?
    private var isCompiling = false
    private var pendingCallbacks: [(WKContentRuleList?) -> Void] = []

    // Verification allowlist rules MUST remain at the end so ignore-previous-rules overrides blocking rules.
    private static let rulesJSON = #"""
    [
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)?(doubleclick\\.net|googlesyndication\\.com|googleadservices\\.com|adservice\\.google\\.com|popads\\.net|popcash\\.net|propellerads\\.com|exoclick\\.com|trafficjunky\\.net|adsterra\\.com|juicyads\\.com|clickadu\\.com|hilltopads\\.net|monetag\\.com|profitablegatecpm\\.com|highperformanceformat\\.com|mgid\\.com|taboola\\.com|outbrain\\.com|adnxs\\.com|pubmatic\\.com|rubiconproject\\.com|openx\\.net|criteo\\.com)/" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)?challenges\\.cloudflare\\.com/" },
        "action": { "type": "ignore-previous-rules" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)?cloudflare\\.com/cdn-cgi/" },
        "action": { "type": "ignore-previous-rules" }
      },
      {
        "trigger": { "url-filter": "^https?://[^/]+/cdn-cgi/" },
        "action": { "type": "ignore-previous-rules" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)?hcaptcha\\.com/" },
        "action": { "type": "ignore-previous-rules" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)?recaptcha\\.net/" },
        "action": { "type": "ignore-previous-rules" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)?google\\.com/recaptcha/" },
        "action": { "type": "ignore-previous-rules" }
      }
    ]
    """#

    func loadRuleList(completion: @escaping (WKContentRuleList?) -> Void) {
        if let list = compiledRuleList {
            completion(list)
            return
        }
        pendingCallbacks.append(completion)
        guard !isCompiling else { return }
        isCompiling = true

        let store = WKContentRuleListStore.default()
        store?.lookUpContentRuleList(forIdentifier: ruleListIdentifier) { [weak self] existing, _ in
            if let existing = existing {
                DispatchQueue.main.async {
                    self?.finishCompile(existing)
                }
                return
            }
            store?.compileContentRuleList(
                forIdentifier: self?.ruleListIdentifier ?? "AvengerAdBlockerV2",
                encodedContentRuleList: Self.rulesJSON
            ) { [weak self] compiled, _ in
                DispatchQueue.main.async {
                    self?.finishCompile(compiled)
                }
            }
        }
    }

    private func finishCompile(_ list: WKContentRuleList?) {
        compiledRuleList = list
        isCompiling = false
        let callbacks = pendingCallbacks
        pendingCallbacks.removeAll()
        callbacks.forEach { $0(list) }
    }

    func apply(to controller: WKUserContentController, enabled: Bool) {
        controller.removeAllContentRuleLists()
        guard enabled else { return }
        loadRuleList { list in
            guard let list = list else { return }
            controller.add(list)
        }
    }
}

// MARK: - Browser Settings Store

final class AvBrowserSettings: ObservableObject {
    @Published var defaultDesktopMode: Bool {
        didSet { UserDefaults.standard.set(defaultDesktopMode, forKey: "av_default_desktop") }
    }
    @Published var adBlockerEnabled: Bool {
        didSet { UserDefaults.standard.set(adBlockerEnabled, forKey: "av_ad_blocker") }
    }
    @Published var popUpBlockerEnabled: Bool {
        didSet { UserDefaults.standard.set(popUpBlockerEnabled, forKey: "av_popup_blocker") }
    }
    @Published var adaptiveDarkMode: Bool {
        didSet { UserDefaults.standard.set(adaptiveDarkMode, forKey: "av_adaptive_dark") }
    }
    @Published var searchEngine: AvSearchEngine {
        didSet { UserDefaults.standard.set(searchEngine.rawValue, forKey: "av_search_engine") }
    }
    @Published var history: [AvHistoryEntry] = [] {
        didSet { saveCodable(history, key: "av_history_v1") }
    }
    @Published var favorites: [AvFavoriteEntry] = [] {
        didSet { saveCodable(favorites, key: "av_favorites_v1") }
    }

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "av_default_desktop") == nil {
            defaults.set(true, forKey: "av_default_desktop")
        }
        if defaults.object(forKey: "av_ad_blocker") == nil {
            defaults.set(true, forKey: "av_ad_blocker")
        }
        if defaults.object(forKey: "av_popup_blocker") == nil {
            defaults.set(true, forKey: "av_popup_blocker")
        }

        self.defaultDesktopMode = defaults.bool(forKey: "av_default_desktop")
        self.adBlockerEnabled = defaults.bool(forKey: "av_ad_blocker")
        self.popUpBlockerEnabled = defaults.bool(forKey: "av_popup_blocker")
        self.adaptiveDarkMode = defaults.bool(forKey: "av_adaptive_dark")
        self.searchEngine = AvSearchEngine(rawValue: defaults.string(forKey: "av_search_engine") ?? "") ?? .google
        self.history = Self.loadCodable([AvHistoryEntry].self, key: "av_history_v1") ?? []
        self.favorites = Self.loadCodable([AvFavoriteEntry].self, key: "av_favorites_v1") ?? [
            AvFavoriteEntry(title: "Google", urlString: "https://www.google.com"),
            AvFavoriteEntry(title: "YouTube", urlString: "https://www.youtube.com"),
            AvFavoriteEntry(title: "GitHub", urlString: "https://github.com")
        ]
    }

    func recordHistory(title: String, urlString: String) {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !AvVerificationGuard.isVerificationURL(url) else { return }

        if let first = history.first, first.urlString == urlString {
            history[0].visitedAt = Date()
            if !title.isEmpty { history[0].title = title }
            return
        }
        let cleanTitle = title.isEmpty ? (url.host ?? urlString) : title
        history.insert(AvHistoryEntry(title: cleanTitle, urlString: urlString), at: 0)
        if history.count > 200 {
            history = Array(history.prefix(200))
        }
    }

    func isFavorite(_ urlString: String) -> Bool {
        favorites.contains(where: { $0.urlString == urlString })
    }

    func toggleFavorite(title: String, urlString: String) {
        if let idx = favorites.firstIndex(where: { $0.urlString == urlString }) {
            favorites.remove(at: idx)
        } else {
            let cleanTitle = title.isEmpty ? (URL(string: urlString)?.host ?? urlString) : title
            favorites.insert(AvFavoriteEntry(title: cleanTitle, urlString: urlString), at: 0)
        }
    }

    func clearHistory() {
        history.removeAll()
    }

    private func saveCodable<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

// MARK: - Single-Stream Fallback Downloader (with live size, speed & resume)

final class AvSingleStreamDownloader: NSObject, URLSessionDataDelegate {
    private let baseRequest: URLRequest
    private let partialURL: URL
    private let destinationURL: URL
    private let validateMedia: Bool
    private let onProgress: (Int64, Int64, Double) -> Void

    private let lock = NSLock()
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var fileHandle: FileHandle?
    private var continuation: CheckedContinuation<Void, Error>?
    private var didFinish = false
    private var bytesWritten: Int64 = 0
    private var totalExpected: Int64 = -1
    private var lastReportTime = Date()
    private var lastReportBytes: Int64 = 0
    private var smoothedSpeed: Double = 0
    private var didEmitFirstChunk = false
    private var checkedHTMLHeader = false

    init(
        request: URLRequest,
        partialURL: URL,
        destinationURL: URL,
        validateMedia: Bool,
        onProgress: @escaping (Int64, Int64, Double) -> Void
    ) {
        self.baseRequest = request
        self.partialURL = partialURL
        self.destinationURL = destinationURL
        self.validateMedia = validateMedia
        self.onProgress = onProgress
        super.init()
    }

    func download() async throws {
        let fm = FileManager.default
        let existingSize = (try? fm.attributesOfItem(atPath: partialURL.path)[.size] as? Int64) ?? 0
        var req = baseRequest
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if existingSize > 0 {
            req.setValue("bytes=\(existingSize)-", forHTTPHeaderField: "Range")
        }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 3600
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        let urlSession = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                self.session = urlSession
                self.continuation = cont
                self.bytesWritten = existingSize
                self.lastReportBytes = existingSize
                self.lastReportTime = Date()
                let task = urlSession.dataTask(with: req)
                self.dataTask = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.finish(error: CancellationError(), removePartial: false)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(error: AvDynamicError.invalidMedia("Invalid server response."), removePartial: false)
            return
        }

        if [401, 403, 410, 429, 503].contains(http.statusCode) {
            completionHandler(.cancel)
            finish(error: AvDynamicError.httpStatus(http.statusCode), removePartial: false)
            return
        }
        if !(200...299).contains(http.statusCode) {
            completionHandler(.cancel)
            finish(error: AvDynamicError.httpStatus(http.statusCode), removePartial: false)
            return
        }

        if validateMedia {
            let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType ?? "").lowercased()
            if mime.contains("text/html") || mime.contains("xhtml") || mime.contains("application/json") {
                completionHandler(.cancel)
                finish(error: AvDynamicError.invalidMedia("Server returned HTML instead of video."), removePartial: true)
                return
            }
        }

        let resolvedTotal = AvDownloadFormatters.expectedTotalBytes(from: response)
        let fm = FileManager.default
        let dir = partialURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        do {
            lock.lock()
            if http.statusCode == 206 {
                if !fm.fileExists(atPath: partialURL.path) {
                    fm.createFile(atPath: partialURL.path, contents: nil)
                }
                let fh = try FileHandle(forWritingTo: partialURL)
                try fh.seekToEnd()
                self.fileHandle = fh
                self.totalExpected = resolvedTotal > 0 ? resolvedTotal : -1
                if let cr = http.value(forHTTPHeaderField: "Content-Range"),
                   let slash = cr.lastIndex(of: "/"),
                   let fullTotal = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)),
                   fullTotal > 0 {
                    self.totalExpected = fullTotal
                }
            } else {
                // Server ignored Range header (HTTP 200); start fresh.
                try? fm.removeItem(at: partialURL)
                fm.createFile(atPath: partialURL.path, contents: nil)
                let fh = try FileHandle(forWritingTo: partialURL)
                self.fileHandle = fh
                self.bytesWritten = 0
                self.lastReportBytes = 0
                self.totalExpected = resolvedTotal
            }
            let emitWritten = self.bytesWritten
            let emitTotal = self.totalExpected
            lock.unlock()

            onProgress(emitWritten, emitTotal, 0)
            completionHandler(.allow)
        } catch {
            lock.unlock()
            completionHandler(.cancel)
            finish(error: error, removePartial: false)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !didFinish, let fh = fileHandle else {
            lock.unlock()
            return
        }

        if validateMedia && bytesWritten == 0 && !checkedHTMLHeader {
            checkedHTMLHeader = true
            if let head = String(bytes: data.prefix(128), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               head.hasPrefix("<!doctype") || head.hasPrefix("<html") || head.contains("<title>") {
                lock.unlock()
                dataTask.cancel()
                finish(error: AvDynamicError.invalidMedia("Server returned HTML page instead of file."), removePartial: true)
                return
            }
        }

        do {
            try fh.write(contentsOf: data)
            bytesWritten += Int64(data.count)
        } catch {
            lock.unlock()
            dataTask.cancel()
            finish(error: error, removePartial: false)
            return
        }

        let now = Date()
        let dt = now.timeIntervalSince(lastReportTime)
        var emit: (Int64, Int64, Double)?
        if !didEmitFirstChunk || dt >= 0.35 {
            let delta = max(0, bytesWritten - lastReportBytes)
            if delta > 0 {
                let instant = Double(delta) / max(0.15, dt)
                smoothedSpeed = smoothedSpeed > 0 ? (smoothedSpeed * 0.65 + instant * 0.35) : instant
                didEmitFirstChunk = true
            }
            lastReportBytes = bytesWritten
            lastReportTime = now
            emit = (bytesWritten, totalExpected, smoothedSpeed)
        }
        lock.unlock()

        if let e = emit {
            onProgress(e.0, e.1, e.2)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            finish(error: error, removePartial: false)
            return
        }

        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        try? fileHandle?.close()
        fileHandle = nil
        let finalBytes = bytesWritten
        lock.unlock()

        do {
            let fm = FileManager.default
            try? fm.removeItem(at: destinationURL)
            try fm.moveItem(at: partialURL, to: destinationURL)
            onProgress(finalBytes, finalBytes, 0)
            finish(error: nil, removePartial: false)
        } catch {
            finish(error: error, removePartial: false)
        }
    }

    private func finish(error: Error?, removePartial: Bool) {
        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        didFinish = true
        let cont = continuation
        continuation = nil
        let fh = fileHandle
        fileHandle = nil
        let task = dataTask
        dataTask = nil
        let urlSession = session
        session = nil
        lock.unlock()

        try? fh?.close()
        task?.cancel()
        if error != nil {
            urlSession?.invalidateAndCancel()
        } else {
            urlSession?.finishTasksAndInvalidate()
        }
        if removePartial {
            try? FileManager.default.removeItem(at: partialURL)
        }

        if let error = error {
            cont?.resume(throwing: error)
        } else {
            cont?.resume()
        }
    }
}

// MARK: - Download Manager

@MainActor
final class AvDownloadManager: ObservableObject {
    @Published var items: [AvDownloadItem] = []

    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var cancelledIDs: Set<UUID> = []

    let downloadsDir: URL
    let partsDir: URL
    private let metadataURL: URL

    init() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

        self.downloadsDir = docs.appendingPathComponent("Downloads", isDirectory: true)
        self.partsDir = appSupport.appendingPathComponent("AvDownloadParts", isDirectory: true)
        self.metadataURL = appSupport.appendingPathComponent("AvDownloadsMetadata.json")

        try? fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: partsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: appSupport, withIntermediateDirectories: true)

        loadMetadata()
    }

    func fileURL(for item: AvDownloadItem) -> URL {
        downloadsDir.appendingPathComponent(item.fileName)
    }

    private func partialFileURL(for id: UUID) -> URL {
        partsDir.appendingPathComponent("single_\(id.uuidString).part")
    }

    private func uniqueFileName(desired: String) -> String {
        let fm = FileManager.default
        let cleaned = AvDownloadFormatters.sanitizeFileName(desired)
        let ext = (cleaned as NSString).pathExtension
        let base = ext.isEmpty ? cleaned : (cleaned as NSString).deletingPathExtension

        var candidate = cleaned
        var counter = 2
        while fm.fileExists(atPath: downloadsDir.appendingPathComponent(candidate).path) ||
                items.contains(where: { $0.fileName.lowercased() == candidate.lowercased() }) {
            candidate = ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            counter += 1
        }
        return candidate
    }

    func enqueue(
        url: URL,
        suggestedName: String,
        mimeType: String?,
        pageURL: URL?,
        quality: AvVideoQuality = .original,
        webView: WKWebView?
    ) {
        let fileName = uniqueFileName(desired: suggestedName)
        let category = AvDownloadCategory.infer(from: fileName, mimeType: mimeType)
        let item = AvDownloadItem(
            id: UUID(),
            urlString: url.absoluteString,
            pageURLString: pageURL?.absoluteString,
            fileName: fileName,
            mimeType: mimeType,
            category: category,
            createdAt: Date(),
            quality: quality,
            downloadedBytes: 0,
            totalBytes: -1,
            speedBytesPerSec: 0,
            activeConnections: 0,
            status: .connecting
        )
        items.insert(item, at: 0)
        saveMetadata()
        start(itemID: item.id, webView: webView)
    }

    func start(itemID: UUID, webView: WKWebView?) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }),
              let targetURL = URL(string: items[idx].urlString) else { return }

        cancelledIDs.remove(itemID)
        activeTasks[itemID]?.cancel()
        items[idx].status = .connecting
        items[idx].speedBytesPerSec = 0
        saveMetadata()

        let destURL = fileURL(for: items[idx])
        let partURL = partialFileURL(for: itemID)
        let pageURLString = items[idx].pageURLString
        let isVideo = items[idx].isVideoFile
        let requestedQuality = items[idx].quality
        let partsDirectory = partsDir

        let task = Task { [weak self] in
            guard let self = self else { return }
            var request = URLRequest(url: targetURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData

            if let referer = pageURLString, !referer.isEmpty {
                request.setValue(referer, forHTTPHeaderField: "Referer")
            }

            if let webView = webView {
                let cookies = await self.fetchCookies(from: webView)
                let matching = cookies.filter { cookie in
                    let host = targetURL.host?.lowercased() ?? ""
                    let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    return host == domain || host.hasSuffix(".\(domain)")
                }
                if !matching.isEmpty {
                    let headers = HTTPCookie.requestHeaderFields(with: matching)
                    for (k, v) in headers {
                        request.setValue(v, forHTTPHeaderField: k)
                    }
                }
                if let ua = try? await webView.evaluateJavaScript("navigator.userAgent") as? String, !ua.isEmpty {
                    request.setValue(ua, forHTTPHeaderField: "User-Agent")
                }
            }

            do {
                let dynamicEngine = AvDynamicDownloader(
                    request: request,
                    destinationURL: destURL,
                    partDir: partsDirectory,
                    id: itemID,
                    maxConnections: 6,
                    validateMedia: isVideo,
                    onProgress: { [weak self] written, total, speed, activeConns in
                        Task { @MainActor [weak self] in
                            guard let self = self,
                                  let i = self.items.firstIndex(where: { $0.id == itemID }),
                                  self.items[i].status == .connecting || self.items[i].status == .downloading else {
                                return
                            }
                            self.items[i].downloadedBytes = written
                            if total > 0 { self.items[i].totalBytes = total }
                            self.items[i].speedBytesPerSec = speed
                            self.items[i].activeConnections = activeConns
                            if written > 0 || speed > 0 {
                                self.items[i].status = .downloading
                            }
                        }
                    },
                    onMerging: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self = self,
                                  let i = self.items.firstIndex(where: { $0.id == itemID }) else { return }
                            self.items[i].status = .merging
                            self.items[i].speedBytesPerSec = 0
                            self.items[i].activeConnections = 0
                        }
                    }
                )

                let handledByDynamic: Bool
                do {
                    handledByDynamic = try await dynamicEngine.download()
                } catch AvDynamicError.rangeNotSupported {
                    handledByDynamic = false
                }

                if !handledByDynamic {
                    let singleEngine = AvSingleStreamDownloader(
                        request: request,
                        partialURL: partURL,
                        destinationURL: destURL,
                        validateMedia: isVideo,
                        onProgress: { [weak self] written, total, speed in
                            Task { @MainActor [weak self] in
                                guard let self = self,
                                      let i = self.items.firstIndex(where: { $0.id == itemID }),
                                      self.items[i].status == .connecting || self.items[i].status == .downloading else {
                                    return
                                }
                                self.items[i].downloadedBytes = written
                                if total > 0 { self.items[i].totalBytes = total }
                                self.items[i].speedBytesPerSec = speed
                                self.items[i].activeConnections = 1
                                if written > 0 || speed > 0 {
                                    self.items[i].status = .downloading
                                }
                            }
                        }
                    )
                    try await singleEngine.download()
                }

                // Optional on-device compression for AVAsset-compatible videos (MP4/MOV/M4V)
                var finalURL = destURL
                if isVideo,
                   let preset = requestedQuality.exportPreset,
                   !MKVPlayerView.requiresVLC(for: destURL) {
                    self.updateStatus(itemID, status: .compressing)
                    if let compressed = await self.compressVideo(sourceURL: destURL, preset: preset) {
                        finalURL = compressed
                    }
                }

                let finalSize = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? Int64) ?? 0
                if let i = self.items.firstIndex(where: { $0.id == itemID }) {
                    self.items[i].fileName = finalURL.lastPathComponent
                    self.items[i].downloadedBytes = finalSize
                    self.items[i].totalBytes = finalSize
                    self.items[i].speedBytesPerSec = 0
                    self.items[i].activeConnections = 0
                    self.items[i].status = .completed
                    self.saveMetadata()
                }
                self.activeTasks.removeValue(forKey: itemID)
            } catch is CancellationError {
                self.activeTasks.removeValue(forKey: itemID)
                if !self.cancelledIDs.contains(itemID),
                   let i = self.items.firstIndex(where: { $0.id == itemID }),
                   self.items[i].status != .completed {
                    self.items[i].status = .paused
                    self.items[i].speedBytesPerSec = 0
                    self.items[i].activeConnections = 0
                    self.saveMetadata()
                }
            } catch {
                self.activeTasks.removeValue(forKey: itemID)
                let nsErr = error as NSError
                if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                    if !self.cancelledIDs.contains(itemID),
                       let i = self.items.firstIndex(where: { $0.id == itemID }),
                       self.items[i].status != .completed {
                        self.items[i].status = .paused
                        self.items[i].speedBytesPerSec = 0
                        self.items[i].activeConnections = 0
                        self.saveMetadata()
                    }
                    return
                }
                if let i = self.items.firstIndex(where: { $0.id == itemID }) {
                    self.items[i].status = .failed(error.localizedDescription)
                    self.items[i].speedBytesPerSec = 0
                    self.items[i].activeConnections = 0
                    self.saveMetadata()
                }
            }
        }
        activeTasks[itemID] = task
    }

    func pause(itemID: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].status = .paused
        items[idx].speedBytesPerSec = 0
        items[idx].activeConnections = 0
        activeTasks[itemID]?.cancel()
        activeTasks.removeValue(forKey: itemID)
        saveMetadata()
    }

    func resume(itemID: UUID, webView: WKWebView?) {
        start(itemID: itemID, webView: webView)
    }

    func cancelOrDelete(itemID: UUID) {
        cancelledIDs.insert(itemID)
        activeTasks[itemID]?.cancel()
        activeTasks.removeValue(forKey: itemID)

        if let idx = items.firstIndex(where: { $0.id == itemID }) {
            let file = fileURL(for: items[idx])
            try? FileManager.default.removeItem(at: file)
            items.remove(at: idx)
        }
        AvDynamicDownloader.removeWorkspace(in: partsDir, id: itemID)
        try? FileManager.default.removeItem(at: partialFileURL(for: itemID))
        saveMetadata()
    }

    private func updateStatus(_ itemID: UUID, status: AvDownloadStatus) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[idx].status = status
        items[idx].speedBytesPerSec = 0
        items[idx].activeConnections = 0
    }

    private func fetchCookies(from webView: WKWebView) async -> [HTTPCookie] {
        await withCheckedContinuation { cont in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                cont.resume(returning: cookies)
            }
        }
    }

    private func compressVideo(sourceURL: URL, preset: String) async -> URL? {
        let asset = AVURLAsset(url: sourceURL)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            return nil
        }
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let outURL = downloadsDir.appendingPathComponent("\(baseName)_comp.mp4")
        try? FileManager.default.removeItem(at: outURL)

        session.outputURL = outURL
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously {
                cont.resume()
            }
        }

        if session.status == .completed,
           FileManager.default.fileExists(atPath: outURL.path) {
            try? FileManager.default.removeItem(at: sourceURL)
            let finalDest = sourceURL.deletingPathExtension().appendingPathExtension("mp4")
            try? FileManager.default.removeItem(at: finalDest)
            if (try? FileManager.default.moveItem(at: outURL, to: finalDest)) != nil {
                return finalDest
            }
            return outURL
        }
        try? FileManager.default.removeItem(at: outURL)
        return nil
    }

    private func saveMetadata() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: metadataURL, options: .atomic)
        }
    }

    private func loadMetadata() {
        guard let data = try? Data(contentsOf: metadataURL),
              let loaded = try? JSONDecoder().decode([AvDownloadItem].self, from: data) else {
            return
        }
        let fm = FileManager.default
        items = loaded.map { item in
            var copy = item
            copy.speedBytesPerSec = 0
            copy.activeConnections = 0
            if copy.status.isActive {
                copy.status = .paused
            }
            if copy.status == .completed {
                let path = downloadsDir.appendingPathComponent(copy.fileName).path
                if let size = try? fm.attributesOfItem(atPath: path)[.size] as? Int64 {
                    copy.downloadedBytes = size
                    copy.totalBytes = size
                }
            }
            return copy
        }
    }
}

// MARK: - Browser Tab, Navigation Delegate & Tab Manager

@MainActor
final class AvBrowserTab: ObservableObject, Identifiable {
    let id = UUID()
    let webView: WKWebView

    @Published var urlString: String
    @Published var title: String
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var progress: Double = 0.0
    @Published var isLoading: Bool = false
    @Published var isDesktopMode: Bool
    @Published var snapshot: UIImage?
    @Published var detectedMedia: AvDetectedMedia?

    private let settings: AvBrowserSettings
    private let delegate: AvTabDelegate
    private var observations: [NSKeyValueObservation] = []
    private var mediaScanTask: Task<Void, Never>?

    private static let adaptiveDarkScript = #"""
    (function() {
        'use strict';
        if (window.top !== window.self) return;
        const host = (location.hostname || '').toLowerCase();
        const path = (location.pathname || '').toLowerCase();
        if (/(^|\.)(challenges\.cloudflare\.com|cloudflare\.com|hcaptcha\.com|recaptcha\.net)$/.test(host)) return;
        if (path.startsWith('/cdn-cgi/')) return;
        if (document.querySelector('.cf-turnstile, iframe[src*="challenges.cloudflare.com"], .h-captcha, .g-recaptcha')) return;
        if (document.getElementById('av-adaptive-dark-style')) return;
        const style = document.createElement('style');
        style.id = 'av-adaptive-dark-style';
        style.textContent = `
            html { filter: invert(0.92) hue-rotate(180deg) !important; background: #111 !important; }
            img, video, picture, canvas, svg, iframe { filter: invert(1) hue-rotate(180deg) !important; }
        `;
        (document.head || document.documentElement).appendChild(style);
    })();
    """#

    private static let videoDetectorJS = #"""
    (function() {
        try {
            if (window.top !== window.self) return null;
            const host = (location.hostname || '').toLowerCase();
            if (/(^|\.)(challenges\.cloudflare\.com|cloudflare\.com|hcaptcha\.com|recaptcha\.net)$/.test(host)) return null;
            if (document.querySelector('.cf-turnstile, iframe[src*="challenges.cloudflare.com"]')) return null;

            const adTokens = ['doubleclick', 'googlesyndication', 'popads', 'exoclick', 'adsterra', 'trafficjunky', '/ads/', 'preroll'];
            const videos = Array.from(document.querySelectorAll('video'));
            let best = null;
            for (const v of videos) {
                const src = v.currentSrc || v.src || (v.querySelector('source') ? v.querySelector('source').src : '');
                if (!src || !/^https?:\/\//i.test(src)) continue;
                const lower = src.toLowerCase();
                if (adTokens.some(t => lower.includes(t))) continue;
                const rect = v.getBoundingClientRect();
                const dur = isFinite(v.duration) ? v.duration : 0;
                if (dur > 0 && dur < 15 && rect.width < 420) continue;
                const score = (rect.width * rect.height) + (dur > 30 ? 500000 : 0);
                if (!best || score > best.score) {
                    best = { url: src, title: document.title || 'Video', score };
                }
            }
            return best ? { url: best.url, title: best.title } : null;
        } catch (e) {
            return null;
        }
    })();
    """#

    init(
        initialURL: URL?,
        settings: AvBrowserSettings,
        onOpenNewTab: @escaping (URL) -> Void,
        onPromptDownload: @escaping (AvPendingDownloadPrompt) -> Void,
        onBlockedPopUp: @escaping (String) -> Void
    ) {
        self.settings = settings
        self.isDesktopMode = settings.defaultDesktopMode
        let startString = initialURL?.absoluteString ?? settings.searchEngine.homeURLString
        self.urlString = startString
        self.title = initialURL?.host ?? settings.searchEngine.rawValue

        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.preferredContentMode = settings.defaultDesktopMode ? .desktop : .mobile
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.isElementFullscreenEnabled = true
        config.allowsInlineMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()

        Self.configureScripts(on: config.userContentController, desktopMode: settings.defaultDesktopMode, adaptiveDark: settings.adaptiveDarkMode)
        AvContentBlocker.shared.apply(to: config.userContentController, enabled: settings.adBlockerEnabled)

        let webView = WKWebView(frame: .zero, configuration: config)
        // Always keep native WebKit UA paired with preferredContentMode so Cloudflare Turnstile passes cleanly.
        webView.customUserAgent = nil
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView

        let navDelegate = AvTabDelegate(
            settings: settings,
            isDesktopProvider: { [weak settings] in settings?.defaultDesktopMode ?? true },
            onOpenNewTab: onOpenNewTab,
            onPromptDownload: onPromptDownload,
            onBlockedPopUp: onBlockedPopUp
        )
        self.delegate = navDelegate
        navDelegate.tabRef = self
        webView.navigationDelegate = navDelegate
        webView.uiDelegate = navDelegate

        observeWebView()
        load(input: startString)
    }

    static func configureScripts(on controller: WKUserContentController, desktopMode: Bool, adaptiveDark: Bool) {
        controller.removeAllUserScripts()
        if desktopMode {
            let stealth = WKUserScript(
                source: DesktopStealthScript.script,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            controller.addUserScript(stealth)
        }
        if adaptiveDark {
            let dark = WKUserScript(
                source: adaptiveDarkScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
            controller.addUserScript(dark)
        }
    }

    func applySettingsRefresh(reload: Bool) {
        Self.configureScripts(on: webView.configuration.userContentController, desktopMode: isDesktopMode, adaptiveDark: settings.adaptiveDarkMode)
        AvContentBlocker.shared.apply(to: webView.configuration.userContentController, enabled: settings.adBlockerEnabled)
        webView.customUserAgent = nil
        if reload {
            if let current = webView.url {
                webView.load(URLRequest(url: current))
            } else {
                webView.reload()
            }
        }
    }

    func toggleDesktopMobileMode() {
        isDesktopMode.toggle()
        detectedMedia = nil
        Self.configureScripts(on: webView.configuration.userContentController, desktopMode: isDesktopMode, adaptiveDark: settings.adaptiveDarkMode)
        webView.customUserAgent = nil
        if let current = webView.url {
            webView.load(URLRequest(url: current))
        } else {
            webView.reload()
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
                Task { @MainActor in
                    guard let self = self else { return }
                    self.isLoading = wv.isLoading
                    if !wv.isLoading {
                        self.scheduleMediaScan()
                        if let currentURL = wv.url?.absoluteString {
                            self.settings.recordHistory(title: wv.title ?? "", urlString: currentURL)
                        }
                    } else {
                        self.detectedMedia = nil
                    }
                }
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

    func scheduleMediaScan() {
        mediaScanTask?.cancel()
        mediaScanTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self = self, !Task.isCancelled else { return }
            if let url = self.webView.url, AvVerificationGuard.isVerificationURL(url) {
                self.detectedMedia = nil
                return
            }
            if let raw = try? await self.webView.evaluateJavaScript(Self.videoDetectorJS) as? [String: Any],
               let mediaURLString = raw["url"] as? String,
               let mediaURL = URL(string: mediaURLString) {
                let mediaTitle = (raw["title"] as? String) ?? self.title
                self.detectedMedia = AvDetectedMedia(url: mediaURL, title: mediaTitle, isVideoStream: true)
            } else {
                self.detectedMedia = nil
            }
        }
    }

    func load(input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let resolved = resolveURLOrSearch(trimmed) else { return }
        let target = isDesktopMode ? (Self.rewriteMobileHost(resolved) ?? resolved) : resolved
        urlString = target.absoluteString
        detectedMedia = nil
        webView.load(URLRequest(url: target))
    }

    func goHome() {
        load(input: settings.searchEngine.homeURLString)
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
        let cfg = WKSnapshotConfiguration()
        cfg.snapshotWidth = 360
        webView.takeSnapshot(with: cfg) { [weak self] image, _ in
            guard let image = image else { return }
            Task { @MainActor in self?.snapshot = image }
        }
    }

    func saveFullPageScreenshot(completion: @escaping (Bool, String) -> Void) {
        let cfg = WKPDFConfiguration()
        webView.createPDF(configuration: cfg) { result in
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    completion(false, error.localizedDescription)
                }
            case .success(let pdfData):
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let provider = CGDataProvider(data: pdfData as CFData),
                          let doc = CGPDFDocument(provider),
                          doc.numberOfPages > 0 else {
                        DispatchQueue.main.async {
                            completion(false, "Unable to render webpage PDF.")
                        }
                        return
                    }

                    let pageRects: [CGRect] = (1...doc.numberOfPages).compactMap {
                        doc.page(at: $0)?.getBoxRect(.mediaBox)
                    }
                    guard !pageRects.isEmpty else {
                        DispatchQueue.main.async { completion(false, "Empty webpage.") }
                        return
                    }

                    let maxWidth = pageRects.map(\.width).max() ?? 390
                    let scale: CGFloat = min(2.0, 1080.0 / max(1, maxWidth))
                    let rawTotalHeight = pageRects.reduce(0) { $0 + $1.height } * scale
                    let totalHeight = min(12_000, rawTotalHeight)
                    let size = CGSize(width: maxWidth * scale, height: max(1, totalHeight))

                    let renderer = UIGraphicsImageRenderer(size: size)
                    let image = renderer.image { ctx in
                        UIColor.white.setFill()
                        ctx.fill(CGRect(origin: .zero, size: size))
                        var yOffset: CGFloat = 0
                        for idx in 1...doc.numberOfPages {
                            guard let page = doc.page(at: idx), yOffset < totalHeight else { break }
                            let box = page.getBoxRect(.mediaBox)
                            let pageH = box.height * scale
                            ctx.cgContext.saveGState()
                            ctx.cgContext.translateBy(x: 0, y: yOffset + pageH)
                            ctx.cgContext.scaleBy(x: scale, y: -scale)
                            ctx.cgContext.drawPDFPage(page)
                            ctx.cgContext.restoreGState()
                            yOffset += pageH
                        }
                    }

                    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                        guard status == .authorized || status == .limited else {
                            DispatchQueue.main.async {
                                completion(false, "Photos permission denied in iOS Settings.")
                            }
                            return
                        }
                        PHPhotoLibrary.shared().performChanges {
                            PHAssetChangeRequest.creationRequestForAsset(from: image)
                        } completionHandler: { ok, err in
                            DispatchQueue.main.async {
                                completion(ok, ok ? "Full-page screenshot saved to Photos." : (err?.localizedDescription ?? "Save failed."))
                            }
                        }
                    }
                }
            }
        }
    }

    func resolveURLOrSearch(_ input: String) -> URL? {
        let lower = input.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: input)
        }
        if input.contains(" ") {
            return settings.searchEngine.searchURL(for: input)
        }
        let localOrIPPattern = #"^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?(/.*)?$"#
        if lower.range(of: localOrIPPattern, options: .regularExpression) != nil {
            return URL(string: "http://\(input)")
        }
        let domainPattern = #"^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}(:\d+)?(/.*)?$"#
        if lower.range(of: domainPattern, options: .regularExpression) != nil {
            return URL(string: "https://\(input)")
        }
        return settings.searchEngine.searchURL(for: input)
    }

    static func rewriteMobileHost(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased() else { return nil }
        if AvVerificationGuard.isVerificationURL(url) { return nil }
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

final class AvTabDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var tabRef: AvBrowserTab?
    private let settings: AvBrowserSettings
    private let isDesktopProvider: () -> Bool
    private let onOpenNewTab: (URL) -> Void
    private let onPromptDownload: (AvPendingDownloadPrompt) -> Void
    private let onBlockedPopUp: (String) -> Void
    private var lastRewrittenHost: String?

    private static let downloadableExtensions: Set<String> = [
        "mkv", "mp4", "avi", "mov", "m4v", "webm", "flv", "wmv", "ts", "m2ts", "ogv", "vob",
        "zip", "rar", "7z", "tar", "gz", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "apk", "ipa", "exe", "dmg", "iso", "mp3", "m4a", "wav", "flac"
    ]

    init(
        settings: AvBrowserSettings,
        isDesktopProvider: @escaping () -> Bool,
        onOpenNewTab: @escaping (URL) -> Void,
        onPromptDownload: @escaping (AvPendingDownloadPrompt) -> Void,
        onBlockedPopUp: @escaping (String) -> Void
    ) {
        self.settings = settings
        self.isDesktopProvider = isDesktopProvider
        self.onOpenNewTab = onOpenNewTab
        self.onPromptDownload = onPromptDownload
        self.onBlockedPopUp = onBlockedPopUp
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        let desktopOn = tabRef?.isDesktopMode ?? isDesktopProvider()
        preferences.allowsContentJavaScript = true
        preferences.preferredContentMode = desktopOn ? .desktop : .mobile

        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel, preferences)
            return
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

        // Allow internal frames required by Cloudflare Turnstile and captcha widgets.
        if scheme == "about" {
            let raw = url.absoluteString.lowercased()
            decisionHandler((raw == "about:blank" || raw == "about:srcdoc") ? .allow : .cancel, preferences)
            return
        }

        if !isMainFrame && (scheme == "blob" || scheme == "data") {
            decisionHandler(.allow, preferences)
            return
        }

        guard scheme == "http" || scheme == "https" else {
            decisionHandler(.cancel, preferences)
            return
        }

        // Always allow verification requests before blocker or rewrite checks.
        if AvVerificationGuard.isVerificationURL(url) {
            decisionHandler(.allow, preferences)
            return
        }

        if settings.adBlockerEnabled && AvVerificationGuard.isKnownAdURL(url) {
            decisionHandler(.cancel, preferences)
            return
        }

        if navigationAction.shouldPerformDownload {
            let name = AvDownloadFormatters.extractFileName(from: nil, url: url)
            let isVideo = AvDownloadCategory.infer(from: name) == .videos
            let prompt = AvPendingDownloadPrompt(
                url: url,
                suggestedName: name,
                mimeType: nil,
                pageURL: webView.url,
                isVideo: isVideo
            )
            Task { @MainActor in self.onPromptDownload(prompt) }
            decisionHandler(.cancel, preferences)
            return
        }

        if desktopOn && isMainFrame,
           let host = url.host?.lowercased(),
           lastRewrittenHost != host,
           let desktopURL = AvBrowserTab.rewriteMobileHost(url) {
            lastRewrittenHost = host
            webView.load(URLRequest(url: desktopURL))
            decisionHandler(.cancel, preferences)
            return
        }

        decisionHandler(.allow, preferences)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        guard let url = navigationResponse.response.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !AvVerificationGuard.isVerificationURL(url) else {
            decisionHandler(.allow)
            return
        }

        let http = navigationResponse.response as? HTTPURLResponse
        let mime = (http?.value(forHTTPHeaderField: "Content-Type") ?? navigationResponse.response.mimeType ?? "").lowercased()
        let contentDisposition = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        let ext = url.pathExtension.lowercased()

        let isAttachment = contentDisposition.contains("attachment")
        let isHTML = mime.contains("text/html") || mime.contains("application/xhtml+xml")
        let shouldDownload = navigationResponse.isForMainFrame && (
            isAttachment ||
            (!navigationResponse.canShowMIMEType && !isHTML && !mime.isEmpty) ||
            (Self.downloadableExtensions.contains(ext) && !isHTML)
        )

        if shouldDownload {
            let name = AvDownloadFormatters.extractFileName(from: http, url: url)
            let isVideo = AvDownloadCategory.infer(from: name, mimeType: mime) == .videos
            let prompt = AvPendingDownloadPrompt(
                url: url,
                suggestedName: name,
                mimeType: mime.isEmpty ? nil : mime,
                pageURL: webView.url,
                isVideo: isVideo
            )
            Task { @MainActor in self.onPromptDownload(prompt) }
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }

        if AvVerificationGuard.isVerificationURL(url) {
            webView.load(URLRequest(url: url))
            return nil
        }

        if settings.popUpBlockerEnabled {
            if settings.adBlockerEnabled && AvVerificationGuard.isKnownAdURL(url) {
                Task { @MainActor in self.onBlockedPopUp(url.host ?? "ad") }
                return nil
            }
            if navigationAction.navigationType != .linkActivated {
                Task { @MainActor in self.onBlockedPopUp(url.host ?? "pop-up") }
                return nil
            }
        }

        Task { @MainActor in self.onOpenNewTab(url) }
        return nil
    }
}

@MainActor
final class AvTabManager: ObservableObject {
    @Published var tabs: [AvBrowserTab] = []
    @Published var activeTabID: UUID = UUID()

    private let settings: AvBrowserSettings
    private let onPromptDownload: (AvPendingDownloadPrompt) -> Void
    private let onBlockedPopUp: (String) -> Void

    var activeTab: AvBrowserTab {
        tabs.first(where: { $0.id == activeTabID }) ?? tabs[0]
    }

    init(
        settings: AvBrowserSettings,
        onPromptDownload: @escaping (AvPendingDownloadPrompt) -> Void,
        onBlockedPopUp: @escaping (String) -> Void
    ) {
        self.settings = settings
        self.onPromptDownload = onPromptDownload
        self.onBlockedPopUp = onBlockedPopUp

        let first = makeTab(url: nil)
        tabs = [first]
        activeTabID = first.id
    }

    private func makeTab(url: URL?) -> AvBrowserTab {
        AvBrowserTab(
            initialURL: url,
            settings: settings,
            onOpenNewTab: { [weak self] newURL in
                self?.openNewTab(url: newURL)
            },
            onPromptDownload: onPromptDownload,
            onBlockedPopUp: onBlockedPopUp
        )
    }

    func openNewTab(url: URL? = nil) {
        if !tabs.isEmpty {
            activeTab.captureSnapshot()
        }
        let fresh = makeTab(url: url)
        tabs.append(fresh)
        activeTabID = fresh.id
    }

    func selectTab(_ tab: AvBrowserTab) {
        if activeTabID != tab.id {
            activeTab.captureSnapshot()
            activeTabID = tab.id
        }
    }

    func closeTab(_ tab: AvBrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tab.webView.stopLoading()
        tabs.remove(at: index)

        if tabs.isEmpty {
            let fresh = makeTab(url: nil)
            tabs = [fresh]
            activeTabID = fresh.id
        } else if activeTabID == tab.id {
            activeTabID = tabs[max(0, min(index, tabs.count - 1))].id
        }
    }

    func closeAllTabs() {
        tabs.forEach { $0.webView.stopLoading() }
        let fresh = makeTab(url: nil)
        tabs = [fresh]
        activeTabID = fresh.id
    }

    func refreshAllTabsSettings() {
        for tab in tabs {
            tab.applySettingsRefresh(reload: tab.id == activeTabID)
        }
    }
}

// MARK: - UIKit Bridges

struct AvWebViewContainer: UIViewRepresentable {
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

struct AvSelectAllTextField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onSubmit: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.placeholder = placeholder
        tf.keyboardType = .URL
        tf.returnKeyType = .go
        tf.autocapitalizationType = .none
        tf.autocorrectionType = .no
        tf.clearButtonMode = .never
        tf.textColor = .label
        tf.font = .systemFont(ofSize: 15, weight: .medium)
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        DispatchQueue.main.async {
            tf.becomeFirstResponder()
            tf.selectAll(nil)
        }
        return tf
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        let parent: AvSelectAllTextField
        init(_ parent: AvSelectAllTextField) { self.parent = parent }

        @objc func textChanged(_ sender: UITextField) {
            parent.text = sender.text ?? ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                textField.selectAll(nil)
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            parent.onSubmit()
            return true
        }
    }
}

struct AvNativeVideoPlayer: UIViewControllerRepresentable {
    let url: URL
    let title: String

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        let controller = AVPlayerViewController()
        let player = AVPlayer(url: url)
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        player.play()
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: ()) {
        uiViewController.player?.pause()
        uiViewController.player = nil
    }
}

struct AvShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Downloads Sheet

struct AvDownloadsSheet: View {
    @ObservedObject var downloadManager: AvDownloadManager
    let activeWebView: WKWebView?
    let onPlayVideo: (AvPlayableVideo) -> Void
    let onRefreshLink: (String) -> Void
    let onStatusToast: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCategory: AvDownloadCategory = .all
    @State private var sharePayload: AvSharePayload?

    private var filteredItems: [AvDownloadItem] {
        if selectedCategory == .all { return downloadManager.items }
        return downloadManager.items.filter { $0.category == selectedCategory }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AvDownloadCategory.allCases) { category in
                            Button {
                                selectedCategory = category
                            } label: {
                                Label(category.rawValue, systemImage: category.iconName)
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(
                                        selectedCategory == category
                                            ? Color.blue
                                            : Color(uiColor: .secondarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(selectedCategory == category ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                }

                if filteredItems.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 46))
                            .foregroundStyle(.secondary)
                        Text("No \(selectedCategory == .all ? "" : selectedCategory.rawValue.lowercased() + " ")downloads yet")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(filteredItems) { item in
                                AvDownloadRowCard(
                                    item: item,
                                    onPause: { downloadManager.pause(itemID: item.id) },
                                    onResume: { downloadManager.resume(itemID: item.id, webView: activeWebView) },
                                    onCancelDelete: { downloadManager.cancelOrDelete(itemID: item.id) },
                                    onPlay: {
                                        let url = downloadManager.fileURL(for: item)
                                        if FileManager.default.fileExists(atPath: url.path) {
                                            dismiss()
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                                onPlayVideo(AvPlayableVideo(url: url, title: item.fileName))
                                            }
                                        } else {
                                            onStatusToast("File not found on disk.")
                                        }
                                    },
                                    onSaveImage: {
                                        let url = downloadManager.fileURL(for: item)
                                        guard let data = try? Data(contentsOf: url),
                                              let image = UIImage(data: data) else {
                                            onStatusToast("Could not read image.")
                                            return
                                        }
                                        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                                            guard status == .authorized || status == .limited else {
                                                DispatchQueue.main.async { onStatusToast("Photos permission denied.") }
                                                return
                                            }
                                            PHPhotoLibrary.shared().performChanges {
                                                PHAssetChangeRequest.creationRequestForAsset(from: image)
                                            } completionHandler: { ok, _ in
                                                DispatchQueue.main.async {
                                                    onStatusToast(ok ? "Saved image to Photos." : "Failed to save image.")
                                                }
                                            }
                                        }
                                    },
                                    onShare: {
                                        let url = downloadManager.fileURL(for: item)
                                        if FileManager.default.fileExists(atPath: url.path) {
                                            sharePayload = AvSharePayload(url: url)
                                        } else {
                                            onStatusToast("File not found.")
                                        }
                                    },
                                    onRefreshPage: {
                                        if let page = item.pageURLString {
                                            dismiss()
                                            onRefreshLink(page)
                                        } else {
                                            downloadManager.resume(itemID: item.id, webView: activeWebView)
                                        }
                                    }
                                )
                            }
                        }
                        .padding()
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(item: $sharePayload) { payload in
                AvShareSheet(url: payload.url)
            }
        }
    }
}

struct AvDownloadRowCard: View {
    let item: AvDownloadItem
    let onPause: () -> Void
    let onResume: () -> Void
    let onCancelDelete: () -> Void
    let onPlay: () -> Void
    let onSaveImage: () -> Void
    let onShare: () -> Void
    let onRefreshPage: () -> Void

    private var iconName: String {
        switch item.category {
        case .videos: return "film.fill"
        case .images: return "photo.fill"
        case .docs: return "doc.text.fill"
        default: return "arrow.down.doc.fill"
        }
    }

    private var tintColor: Color {
        switch item.status {
        case .completed: return .green
        case .paused: return .orange
        case .failed: return .red
        default: return .blue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: iconName)
                    .font(.title3)
                    .foregroundStyle(tintColor)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)

                    HStack(spacing: 4) {
                        Text(item.fileExtensionUpper)
                        Text("•")
                        Text(AvDownloadFormatters.timestamp(item.createdAt))
                        if item.status == .downloading && item.activeConnections > 1 {
                            Text("• \(item.activeConnections)x")
                                .foregroundStyle(.blue)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                Text(item.percentageText)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(tintColor)
            }

            if item.status != .completed {
                ProgressView(value: item.progressFraction)
                    .tint(tintColor)
            }

            HStack {
                Text(AvDownloadFormatters.statusLeftText(for: item))
                    .font(.caption)
                    .foregroundStyle(isFailure ? .red : .secondary)
                    .lineLimit(1)

                Spacer()

                Text(AvDownloadFormatters.statusRightText(for: item))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(tintColor)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                switch item.status {
                case .connecting, .downloading:
                    pillButton("Pause", icon: "pause.fill", color: .blue, action: onPause)
                    pillButton("Cancel", icon: "xmark", color: .red, action: onCancelDelete)
                case .merging, .compressing:
                    ProgressView()
                        .controlSize(.small)
                    Spacer()
                case .paused:
                    pillButton("Resume", icon: "play.fill", color: .green, action: onResume)
                    pillButton("Cancel", icon: "xmark", color: .red, action: onCancelDelete)
                case .failed:
                    pillButton("Retry", icon: "arrow.clockwise", color: .blue, action: onResume)
                    if item.pageURLString != nil {
                        pillButton("Refresh", icon: "safari", color: .orange, action: onRefreshPage)
                    }
                    pillButton("Delete", icon: "trash", color: .red, action: onCancelDelete)
                case .completed:
                    if item.isVideoFile {
                        pillButton("Play", icon: "play.fill", color: .blue, action: onPlay)
                    } else if item.isImageFile {
                        pillButton("Save", icon: "square.and.arrow.down", color: .green, action: onSaveImage)
                    }
                    pillButton("Share", icon: "square.and.arrow.up", color: .secondary, action: onShare)
                    Spacer()
                    Button(role: .destructive, action: onCancelDelete) {
                        Image(systemName: "trash")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(8)
                            .background(Color.red.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var isFailure: Bool {
        if case .failed = item.status { return true }
        return false
    }

    private func pillButton(_ label: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(color.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Tabs, History, Favorites, Settings & Quality Sheets

struct AvTabsSheet: View {
    @ObservedObject var tabManager: AvTabManager
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(tabManager.tabs) { tab in
                        VStack(spacing: 0) {
                            ZStack(alignment: .topTrailing) {
                                Group {
                                    if let snap = tab.snapshot {
                                        Image(uiImage: snap)
                                            .resizable()
                                            .scaledToFill()
                                    } else {
                                        Color(uiColor: .tertiarySystemGroupedBackground)
                                            .overlay(
                                                Image(systemName: "globe")
                                                    .font(.title)
                                                    .foregroundStyle(.secondary)
                                            )
                                    }
                                }
                                .frame(height: 150)
                                .clipped()

                                Button {
                                    tabManager.closeTab(tab)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .padding(7)
                                        .background(.black.opacity(0.65), in: Circle())
                                }
                                .padding(8)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(tab.title)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Text(URL(string: tab.urlString)?.host ?? tab.urlString)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(tab.id == tabManager.activeTabID ? Color.blue : Color.clear, lineWidth: 2)
                        )
                        .onTapGesture {
                            tabManager.selectTab(tab)
                            dismiss()
                        }
                    }
                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("\(tabManager.tabs.count) Tab\(tabManager.tabs.count == 1 ? "" : "s")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close All", role: .destructive) {
                        tabManager.closeAllTabs()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack {
                        Button {
                            tabManager.openNewTab()
                            dismiss()
                        } label: {
                            Image(systemName: "plus")
                        }
                        Button("Done") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }
}

struct AvHistorySheet: View {
    @ObservedObject var settings: AvBrowserSettings
    let onSelectURL: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if settings.history.isEmpty {
                    Text("No browsing history yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.history) { entry in
                        Button {
                            onSelectURL(entry.urlString)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(entry.urlString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !settings.history.isEmpty {
                        Button("Clear", role: .destructive) {
                            settings.clearHistory()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct AvFavoritesSheet: View {
    @ObservedObject var settings: AvBrowserSettings
    let onSelectURL: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if settings.favorites.isEmpty {
                    Text("No favorites saved yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.favorites) { fav in
                        Button {
                            onSelectURL(fav.urlString)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(fav.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(fav.urlString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .onDelete { offsets in
                        settings.favorites.remove(atOffsets: offsets)
                    }
                }
            }
            .navigationTitle("Favorites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct AvSettingsSheet: View {
    @ObservedObject var settings: AvBrowserSettings
    let onChanged: () -> Void
    let onClearSiteData: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Browsing") {
                    Toggle("Desktop Mode by Default", isOn: $settings.defaultDesktopMode)
                        .onChange(of: settings.defaultDesktopMode) { _ in onChanged() }
                    Toggle("Adaptive Dark Mode", isOn: $settings.adaptiveDarkMode)
                        .onChange(of: settings.adaptiveDarkMode) { _ in onChanged() }
                    Picker("Search Engine", selection: $settings.searchEngine) {
                        ForEach(AvSearchEngine.allCases) { engine in
                            Text(engine.rawValue).tag(engine)
                        }
                    }
                }

                Section("Protection") {
                    Toggle("Ad Blocker", isOn: $settings.adBlockerEnabled)
                        .onChange(of: settings.adBlockerEnabled) { _ in onChanged() }
                    Toggle("Pop-up Blocker", isOn: $settings.popUpBlockerEnabled)
                    Text("Cloudflare Turnstile, hCaptcha, and reCAPTCHA verification frames stay allowlisted so human checks can pass.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Privacy") {
                    Button("Clear Cookies & Website Data", role: .destructive) {
                        onClearSiteData()
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

struct AvQualitySheet: View {
    let prompt: AvPendingDownloadPrompt
    let onConfirm: (AvVideoQuality) -> Void
    @Environment(\.dismiss) private var dismiss

    private var isMKVLike: Bool {
        MKVPlayerView.requiresVLC(for: prompt.url) ||
        MKVPlayerView.supportedExtensions.contains((prompt.suggestedName as NSString).pathExtension.lowercased())
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(prompt.suggestedName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                }

                Section(prompt.isVideo ? "Choose Quality" : "Download File") {
                    if prompt.isVideo && !isMKVLike {
                        ForEach(AvVideoQuality.allCases) { quality in
                            Button {
                                dismiss()
                                onConfirm(quality)
                            } label: {
                                Label(quality.rawValue, systemImage: quality == .original ? "sparkles" : "arrow.down.circle")
                            }
                        }
                    } else {
                        Button {
                            dismiss()
                            onConfirm(.original)
                        } label: {
                            Label(
                                isMKVLike ? "Download Original (MKV / Full Quality)" : "Download Original File",
                                systemImage: "arrow.down.circle.fill"
                            )
                        }
                        if isMKVLike {
                            Text("MKV files keep full original quality and play directly via the built-in VLC player.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Start Download")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Main ContentView (Liquid Glass Browser Interface)

struct ContentView: View {
    @StateObject private var settings: AvBrowserSettings
    @StateObject private var downloadManager: AvDownloadManager
    @StateObject private var tabManager: AvTabManager

    @State private var isEditingAddress = false
    @State private var addressInput = ""

    @State private var showTabs = false
    @State private var showDownloads = false
    @State private var showHistory = false
    @State private var showFavorites = false
    @State private var showSettings = false

    @State private var pendingDownload: AvPendingDownloadPrompt?
    @State private var playingVideo: AvPlayableVideo?
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?

    init() {
        let sharedSettings = AvBrowserSettings()
        let sharedDownloads = AvDownloadManager()

        var promptBridge: ((AvPendingDownloadPrompt) -> Void)?
        var popUpBridge: ((String) -> Void)?

        let manager = AvTabManager(
            settings: sharedSettings,
            onPromptDownload: { prompt in promptBridge?(prompt) },
            onBlocked
