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
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
