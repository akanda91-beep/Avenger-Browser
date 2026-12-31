import SwiftUI
import UIKit

@MainActor
final class AvBackgroundEvents: NSObject, UIApplicationDelegate {
    private static var completion: (() -> Void)?
    private static var drained = false

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == AvDownloadManager.backgroundID else { completionHandler(); return }
        Self.completion = completionHandler
        _ = AvDownloadManager.shared
        if Self.drained { Self.finish() }
    }

    static func finish() {
        guard let callback = completion else { drained = true; return }
        completion = nil
        drained = false
        callback()
    }
}

@main
struct DesktopBrowserApp: App {
    @UIApplicationDelegateAdaptor(AvBackgroundEvents.self) private var delegate
    init() { AvStartup.mark("App initialized") }
    var body: some Scene {
        WindowGroup { AvStartupScreen() }
    }
}

enum AvStartup {
    private static let lock = NSLock()
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AvengerLaunchTrace-v1.txt")
    static let previous = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    private static var events: [String] = []
    private static var done = false
    private static let start = ProcessInfo.processInfo.systemUptime

    static func mark(_ stage: String, finish: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard !done, events.count < 80 else { return }
        _ = previous
        let origin = start
        let ms = Int((ProcessInfo.processInfo.systemUptime - origin) * 1000)
        events.append("\(ms) ms  \(stage)")
        done = finish
        do {
            if events.count == 1 {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try Data(events.joined(separator: "\n").utf8).write(to: file, options: .atomic)
        } catch { print("Startup trace unavailable") }
    }
}

private struct AvStartupScreen: View {
    @State private var testing = false
    @State private var responsive = false
    var body: some View {
        if testing {
            ContentView()
                .overlay(alignment: .top) {
                    Text(responsive ? "UI responded" : "Testing startup…")
                        .font(.caption.bold()).padding(8).background(.regularMaterial, in: Capsule())
                        .allowsHitTesting(false)
                }
                .onAppear {
                    AvStartup.mark("Browser appeared")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        AvStartup.mark("UI responded after two seconds", finish: true)
                        responsive = true
                    }
                }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Avenger startup test").font(.title.bold())
                    Text("If the browser freezes, close and reopen the app. Check the last step below before starting another test.")
                    Button("Start test") {
                        AvStartup.mark("Starting browser")
                        testing = true
                    }.buttonStyle(.borderedProminent)
                    if !AvStartup.previous.isEmpty {
                        Text("Last step").font(.headline)
                        Text(String(AvStartup.previous.split(separator: "\n").last ?? "")).bold()
                        ShareLink(item: AvStartup.previous) { Label("Share previous log", systemImage: "square.and.arrow.up") }
                        Text(AvStartup.previous).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }.padding(24)
            }.onAppear { AvStartup.mark("Test screen appeared") }
        }
    }
}
