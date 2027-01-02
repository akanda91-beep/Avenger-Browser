import AppIntents
import SwiftUI

enum AvCommand {
    case launch, newTab, privateTab, downloads
    case search(String), website(String)

    static func websiteURL(_ value: String) -> URL? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 4096, !text.contains("\\"),
              text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let parts = URLComponents(string: text.contains("://") ? text : "https://" + text),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, host.contains("."),
              parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }
}

@MainActor
final class AvCommandInbox: ObservableObject {
    static let shared = AvCommandInbox()
    @Published private(set) var ticket = UUID()
    private var pending: AvCommand?
    func send(_ command: AvCommand) {
        pending = command
        let id = UUID()
        ticket = id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            if ticket == id { pending = nil }
        }
    }
    func take(_ id: UUID) -> AvCommand? {
        guard id == ticket else { return nil }
        defer { pending = nil }
        return pending
    }
}

struct AvLaunchIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Avenger Browser"
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        AvCommandInbox.shared.send(.launch)
        return .result()
    }
}

struct AvNewTabIntent: AppIntent {
    static var title: LocalizedStringResource = "New Tab"
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        AvCommandInbox.shared.send(.newTab)
        return .result()
    }
}

struct AvPrivateIntent: AppIntent {
    static var title: LocalizedStringResource = "New Private Tab"
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        AvCommandInbox.shared.send(.privateTab)
        return .result()
    }
}

struct AvDownloadsIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Downloads"
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        AvCommandInbox.shared.send(.downloads)
        return .result()
    }
}

struct AvSearchIntent: AppIntent {
    static var title: LocalizedStringResource = "Search the Web"
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "Search terms") var input: String

    @MainActor func perform() async throws -> some IntentResult {
        AvCommandInbox.shared.send(.search(input))
        return .result()
    }
}

struct AvWebsiteIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Website"
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "Website address") var input: String

    @MainActor func perform() async throws -> some IntentResult {
        AvCommandInbox.shared.send(.website(input))
        return .result()
    }
}

struct AvengerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AvLaunchIntent(), phrases: ["Open \(.applicationName)"], shortTitle: "Open Avenger Browser", systemImageName: "safari")
        AppShortcut(intent: AvNewTabIntent(), phrases: ["Open a new tab in \(.applicationName)"], shortTitle: "New Tab", systemImageName: "plus.square")
        AppShortcut(intent: AvPrivateIntent(), phrases: ["Start private browsing in \(.applicationName)"], shortTitle: "New Private Tab", systemImageName: "eyeglasses")
        AppShortcut(intent: AvDownloadsIntent(), phrases: ["Show downloads in \(.applicationName)"], shortTitle: "Open Downloads", systemImageName: "arrow.down.circle")
        AppShortcut(intent: AvSearchIntent(), phrases: ["Search with \(.applicationName)"], shortTitle: "Search the Web", systemImageName: "magnifyingglass")
        AppShortcut(intent: AvWebsiteIntent(), phrases: ["Open a website in \(.applicationName)"], shortTitle: "Open Website", systemImageName: "globe")
    }
}

struct AvShortcutsGuide: View {
    var body: some View {
        List {
            Section {
                Label("Avenger Browser", systemImage: "waveform.circle.fill").font(.title2.bold())
                Text("Open Shortcuts and search for Avenger Browser. Choose an action, or ask Siri using a phrase below.")
            }
            Section("Try saying") {
                Label("Open Avenger Browser", systemImage: "safari")
                Label("Open a new tab in Avenger Browser", systemImage: "plus.square")
                Label("Start private browsing in Avenger Browser", systemImage: "eyeglasses")
                Label("Show downloads in Avenger Browser", systemImage: "arrow.down.circle")
                Label("Search with Avenger Browser", systemImage: "magnifyingglass")
                Label("Open a website in Avenger Browser", systemImage: "globe")
            }
            Section("Privacy") {
                Text("Unlock the device and Avenger when prompted. Private tabs and Downloads respect their own locks. Search and website actions open a new tab in the current browsing mode.")
                Text("Only HTTPS website addresses are accepted. Siri and Shortcuts may keep their own request history.")
            }
        }
    }
}
