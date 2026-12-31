import SwiftUI
import LocalAuthentication
import Security

@MainActor
final class AvLock: ObservableObject {
    static let shared = AvLock()
    @Published var enabled = UserDefaults.standard.bool(forKey: "lock.enabled")
    @Published var message = ""
    @Published var busy = false
    private var cover: UIWindow?
    private var background: Date?
    private var locked = false
    @Published var cold = UserDefaults.standard.bool(forKey: "lock.enabled")
    private var context: LAContext?

    func change(_ phase: ScenePhase) {
        if phase == .background {
            context?.invalidate()
            background = Date()
        }
        if cold { if phase == .active { background = nil }; return }
        if phase != .active {
            if enabled { show() }
            return
        }
        guard enabled else { hide(); return }
        if let background {
            let timeout = 0
            let elapsed = Date().timeIntervalSince(background)
            locked = locked || elapsed < 0 || elapsed >= Double(timeout)
        }
        background = nil
        if locked { show() } else { hide() }
    }

    private func show() {
        guard cover == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.windows.first(where: { $0.isKeyWindow })?.endEditing(true)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 2
        window.backgroundColor = .systemBackground
        window.rootViewController = UIHostingController(rootView: AvUnlock(lock: self))
        cover = window
        window.isHidden = false
    }
    private func hide() { cover?.isHidden = true; cover = nil }

    func verify(changeSetting: Bool) {
        guard !busy else { return }
        busy = true
        message = ""
        let auth = LAContext()
        context = auth
        Task {
            defer { busy = false; context = nil }
            do {
                guard try await auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: changeSetting ? "Change Avenger app lock" : "Unlock Avenger"), background == nil else { return }
                if changeSetting {
                    enabled.toggle()
                    UserDefaults.standard.set(enabled, forKey: "lock.enabled")
                }
                locked = false
                cold = false
                hide()
            } catch { message = "Authentication failed or cancelled. Check your device passcode and try again." }
        }
    }
}

struct AvUnlock: View {
    @ObservedObject var lock: AvLock
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill").font(.system(size: 64)).foregroundColor(.teal)
            Text("Avenger Locked").font(.title.bold())
            Button("Unlock") { lock.verify(changeSetting: false) }.buttonStyle(.borderedProminent).disabled(lock.busy)
            Text(lock.message).font(.footnote)
        }.padding()
    }
}

struct AvLockSettings: View {
    @ObservedObject var lock = AvLock.shared
    var body: some View {
        Form {
            Section {
                Button(lock.enabled ? "Disable App Lock" : "Enable App Lock") { lock.verify(changeSetting: true) }.disabled(lock.busy)
                if !lock.message.isEmpty { Text(lock.message).foregroundColor(.red) }
            } footer: { Text("Protect all Avenger screens, including private tabs and downloads, with Face ID, Touch ID or your device passcode. Files shared outside the app remain accessible.") }
        }
    }
}

private struct AvLogin: Codable, Identifiable {
    var id = UUID()
    var site = ""
    var username = ""
    var password = ""
}

private enum AvKeychain {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "avenger.local.logins.v1", kSecAttrAccount as String: "vault"]
    }
    static func read(_ auth: LAContext) throws -> [AvLogin] {
        var q = query
        q[kSecUseAuthenticationContext as String] = auth
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { throw CocoaError(.fileReadUnknown) }
        return try JSONDecoder().decode([AvLogin].self, from: data)
    }
    static func save(_ entries: [AvLogin], _ auth: LAContext) throws {
        var q = query
        q[kSecUseAuthenticationContext as String] = auth
        let data = try JSONEncoder().encode(entries)
        var status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil) else { throw CocoaError(.fileWriteUnknown) }
            q[kSecAttrAccessControl as String] = access
            q[kSecValueData as String] = data
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct AvPasswords: View {
    @Environment(\.scenePhase) private var phase
    @State private var entries: [AvLogin] = []
    @State private var session: LAContext?
    @State private var pending: LAContext?
    @State private var draft: AvLogin?
    @State private var failure = false
    @State private var filter = ""
    var body: some View {
        Form {
            Section("Apple AutoFill") {
                Text("Enable AutoFill Passwords and Passkeys in iPhone Settings. Tap a supported sign-in field to use the keyboard’s password suggestions.")
            }
            Section("Avenger Vault") {
                if session == nil {
                    Button("Unlock Local Vault", action: unlock).disabled(pending != nil)
                    Text("Manual entries stay on this device. Removing your passcode can erase access. Entries do not sync or fill websites automatically.").font(.footnote)
                } else {
                    Button("Lock Now", action: close)
                    Button("Add Login") { draft = AvLogin() }
                    TextField("Filter by website", text: $filter)
                    ForEach(entries.filter { filter.isEmpty || $0.site.localizedCaseInsensitiveContains(filter) }) { entry in
                        Button { draft = entry } label: {
                            VStack(alignment: .leading) {
                                Text(entry.site).bold()
                                Text(entry.username).foregroundStyle(.secondary)
                                if entries.contains(where: { $0.id != entry.id && $0.password == entry.password }) {
                                    Label("Reused password", systemImage: "exclamationmark.triangle").foregroundColor(.orange)
                                }
                            }
                        }
                    }
                }
            }
        }
        .sheet(item: $draft) { entry in
            AvLoginEditor(entry: entry, existing: entries.contains { $0.id == entry.id }, commit: save)
        }
        .alert("Unable to access Keychain. Check your device passcode and try again.", isPresented: $failure) { Button("OK") {} }
        .onChange(of: phase) { if $0 == .background || ($0 == .inactive && session != nil) { close() } }
        .onDisappear { close() }
    }
    private func close() {
        pending?.invalidate(); pending = nil
        session?.invalidate(); session = nil
        entries = []; draft = nil; filter = ""
    }
    private func unlock() {
        let auth = LAContext()
        pending = auth
        Task { @MainActor in
            defer { if pending === auth { pending = nil } }
            do {
                guard try await auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your Avenger passwords"), pending === auth else { return }
                let records = try await Task.detached { try AvKeychain.read(auth) }.value
                guard pending === auth else { return }
                entries = records; session = auth
            } catch { if pending === auth { failure = true } }
        }
    }
    private func save(_ entry: AvLogin, remove: Bool) {
        guard let session else { return }
        var updated = entries.filter { $0.id != entry.id }
        if !remove { updated.append(entry) }
        do {
            try AvKeychain.save(updated, session)
            entries = updated; draft = nil
        } catch { draft = nil; failure = true }
    }
}

private struct AvLoginEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: AvLogin
    let existing: Bool
    let commit: (AvLogin, Bool) -> Void
    @State private var reveal = false
    @State private var confirm = false
    var body: some View {
        NavigationStack {
            Form {
                TextField("Website", text: $entry.site)
                TextField("Username", text: $entry.username)
                if reveal { TextField("Password", text: $entry.password) }
                else { SecureField("Password", text: $entry.password) }
                Toggle("Show Password", isOn: $reveal)
                Button("Generate 24 Characters") {
                    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!@#$%+-_")
                    entry.password = String((0..<24).map { _ in alphabet.randomElement()! })
                }
                if existing { Button("Delete Login", role: .destructive) { confirm = true } }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(existing ? "Edit Login" : "New Login")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { commit(entry, false) }.disabled(entry.site.isEmpty || entry.password.isEmpty) }
            }
            .confirmationDialog("Delete this login?", isPresented: $confirm) { Button("Delete", role: .destructive) { commit(entry, true) } }
        }
    }
}
