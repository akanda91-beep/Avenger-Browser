import SwiftUI
import LocalAuthentication
import WebKit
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
    var readyForCommand: Bool { !cold && !busy && !locked && cover == nil && background == nil }
    @Published var protectPrivate = UserDefaults.standard.bool(forKey: "lock.private")
    @Published var protectFiles = UserDefaults.standard.bool(forKey: "lock.files")
    var privateVisible = false
    var vaultVisible = false
    var filesVisible = 0
    var protected: Bool { enabled || (protectPrivate && privateVisible) || (protectFiles && filesVisible > 0) }
    func authorize(_ reason: String, then: @escaping () -> Void) {
        guard !busy else { return }
        busy = true
        let auth = LAContext()
        context = auth
        Task { @MainActor in
            defer { busy = false; context = nil }
            do {
                if try await auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason), background == nil, !locked {
                    message = ""
                    then()
                }
            } catch { message = "Authentication cancelled or unavailable." }
        }
    }
    @Published var cold = UserDefaults.standard.bool(forKey: "lock.enabled")
    private var context: LAContext?

    func change(_ phase: ScenePhase) {
        if phase == .background {
            context?.invalidate()
            background = Date()
        }
        if cold { if phase == .active { background = nil }; return }
        if phase != .active {
            if protected || vaultVisible || UserDefaults.standard.bool(forKey: "lock.preview") { show() }
            return
        }
        guard protected || locked else { background = nil; hide(); return }
        if let background {
            let timeout = UserDefaults.standard.integer(forKey: "lock.delay")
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
    @AppStorage("lock.delay") private var seconds = 0
    @AppStorage("lock.preview") private var previews = false
    @ObservedObject var lock = AvLock.shared
    var body: some View {
        Form {
            Section {
                Button(lock.enabled ? "Disable App Lock" : "Enable App Lock") { lock.verify(changeSetting: true) }.disabled(lock.busy)
                Toggle("Lock private tabs", isOn: Binding(get: { lock.protectPrivate }, set: { value in
                    lock.authorize("Change private tab protection") {
                        lock.protectPrivate = value
                        UserDefaults.standard.set(value, forKey: "lock.private")
                    }
                }))
                Toggle("Lock Downloads", isOn: Binding(get: { lock.protectFiles }, set: { value in
                    lock.authorize("Change download protection") {
                        lock.protectFiles = value
                        UserDefaults.standard.set(value, forKey: "lock.files")
                    }
                }))
                Toggle("Hide app previews", isOn: $previews)
                Picker("Lock after leaving", selection: $seconds) {
                    Text("Immediately").tag(0)
                    ForEach([1,5,15], id: \.self) { Text("\($0) min").tag($0 * 60) }
                }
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
    var site = ""
    var page: WKWebView? = nil
    @AppStorage("vault.ask") private var offerSave = false
    @Environment(\.dismiss) private var dismiss
    @State private var filling: AvLogin?
    @State private var feedback = ""
    private func fill(_ item: AvLogin) {
        guard let openedSession = session, let original = page?.url else { return }
        Task { @MainActor in
            let auth = LAContext()
            guard (try? await auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Fill login on " + site)) == true,
                  session === openedSession, phase == .active || phase == .inactive,
                  page?.url == original, entries.contains(where: { $0.id == item.id && $0.password == item.password }) else { return }
            verifiedFill(item)
        }
    }
    private func verifiedFill(_ item: AvLogin) {
        guard let page, session != nil, let url = page.url, url.scheme == "https",
              url.host?.lowercased() == site, url.port == nil || url.port == 443,
              page.hasOnlySecureContent, !page.isLoading, matches.contains(where: { $0.id == item.id })
        else { feedback = "Open a secure sign-in page on the exact saved domain first."; return }
        let script = """
        if (location.origin !== originExpected || !window.isSecureContext || window !== top) return false;
        const visible = f => !f.disabled && !f.readOnly && f.getClientRects().length && getComputedStyle(f).visibility === 'visible';
        const fields = Array.from(document.querySelectorAll('input[type=password]')).filter(visible);
        if (fields.length !== 1 || fields[0].autocomplete === 'new-password') return false;
        const field = fields[0], form = field.form;
        if (!form || new URL(form.action, location.href).origin !== location.origin) return false;
        const user = Array.from(form.querySelectorAll('input[autocomplete=username],input[type=email],input[type=text],input:not([type])')).find(visible);
        const put = (el, value) => {
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(el,value);
            el.dispatchEvent(new Event('input',{bubbles:true}));
            el.dispatchEvent(new Event('change',{bubbles:true}));
        };
        if (user) put(user, account);
        if (!field.isConnected || field.form !== form || new URL(form.action, location.href).origin !== location.origin) return false;
        put(field, secret);
        return true;
        """
        page.callAsyncJavaScript(script, arguments: ["originExpected":"https://" + site,"account":item.username,"secret":item.password], in: nil, in: .defaultClient) { result in
            if ((try? result.get()) as? Bool) == true { close(); dismiss() }
            else { feedback = "No compatible login form found. Use iOS AutoFill or copy the login manually." }
        }
    }
    @AppStorage("vault.idle") private var timeout = 60
    @State private var opened = Date()
    private var matches: [AvLogin] {
        entries.filter { entry in
            let host = URL(string: entry.site.contains("://") ? entry.site : "https://" + entry.site)?.host?.lowercased()
            return (site.isEmpty || host == site.lowercased()) && (filter.isEmpty || entry.site.localizedCaseInsensitiveContains(filter) || entry.username.localizedCaseInsensitiveContains(filter))
        }
    }
    @Environment(\.scenePhase) private var phase
    @State private var entries: [AvLogin] = []
    @State private var session: LAContext?
    @State private var pending: LAContext?
    @State private var draft: AvLogin?
    @State private var failure = false
    @State private var duplicateLogin = false
    @State private var filter = ""
    var body: some View {
        Form {
            Section("Apple AutoFill") {
                Label("Apple Passwords", systemImage: "key.fill").font(.headline)
                DisclosureGroup("Passkeys guide") { Text("Select Create a passkey on a supported site. Confirm the website and account in the iOS prompt. Choose Sign in with a passkey when returning.") }
                DisclosureGroup("Password security tips") { Text("Use a unique password for each site. Store recovery codes separately. Check the exact domain before signing in.") }
                Text("Enable AutoFill Passwords and Passkeys in iPhone Settings. Tap a supported sign-in field to use the keyboard’s password suggestions.")
            }
            Section("Avenger Vault") {
                Toggle("Offer to save or update after sign-in", isOn: $offerSave)
                Text("Normal tabs only. Enter credentials directly in the vault. Avenger never reads your submitted password.").font(.caption).foregroundStyle(.secondary)
                if session == nil {
                    Button("Unlock Local Vault", action: unlock).disabled(pending != nil)
                    Text("Manual entries stay on this device. Removing your passcode can erase access. Use Passwords for This Site to fill a matching HTTPS login with confirmation. Entries stay local.").font(.footnote)
                } else {
                    Button("Lock Now", action: close)
                    Picker("Auto-lock after opening", selection: $timeout) {
                        ForEach([1,2,5,10], id: \.self) { Text("\($0) min").tag($0 * 60) }
                    }
                    if !site.isEmpty { Label(site, systemImage: "globe") }
                    Button(site.isEmpty ? "Add Login" : "Save login for this website") { draft = AvLogin(site: site) }
                    DisclosureGroup("Password Health") {
                        LabeledContent("Shorter than 12 characters", value: String(matches.filter { $0.password.count < 12 }.count))
                        LabeledContent("Reused", value: String(matches.filter { item in entries.contains { $0.id != item.id && $0.password == item.password } }.count))
                    }
                    TextField("Filter by website", text: $filter)
                    if !feedback.isEmpty { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(matches) { entry in
                        if page != nil && !site.isEmpty {
                            Button { filling = entry } label: { Label("Fill " + entry.username, systemImage: "key.fill") }
                        }
                        Button { draft = entry } label: {
                            VStack(alignment: .leading) {
                                Text(entry.site).bold()
                                if entry.password.count < 12 { Text("Short password").foregroundColor(.orange) }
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
        .confirmationDialog("Fill login on \(site)?", isPresented: Binding(get: { filling != nil }, set: { if !$0 { filling = nil } }), titleVisibility: .visible, presenting: filling) { item in
            Button("Fill " + item.username) { fill(item) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("The website will be able to read these credentials. Review the page before signing in.") }
        .sheet(item: $draft) { entry in
            AvLoginEditor(entry: entry, existing: entries.contains { $0.id == entry.id }, canFill: !site.isEmpty && page != nil, commit: save)
        }
        .alert("Login already exists. Open the existing account to update it.", isPresented: $duplicateLogin) { Button("OK") {} }
        .alert("Unable to access Keychain. Check your device passcode and try again.", isPresented: $failure) { Button("OK") {} }
        .onChange(of: phase) { if $0 == .background { close() } }
        .onDisappear { close() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { now in
            if session != nil && now.timeIntervalSince(opened) >= Double(timeout) { close() }
        }
    }
    private func close() {
        AvLock.shared.vaultVisible = false
        pending?.invalidate(); pending = nil
        session?.invalidate(); session = nil
        entries = []; draft = nil; filling = nil; filter = ""; feedback = ""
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
                AvLock.shared.vaultVisible = true; opened = Date(); entries = records; session = auth
            } catch { if pending === auth { failure = true } }
        }
    }
    private func save(_ entry: AvLogin, remove: Bool, suggest: Bool) {
        guard let session else { return }
        var updated = entries.filter { $0.id != entry.id }
        if !remove {
            guard !updated.contains(where: { $0.site.lowercased() == entry.site.lowercased() && $0.username == entry.username }) else { duplicateLogin = true; draft = nil; return }
            updated.append(entry)
        }
        do {
            try AvKeychain.save(updated, session)
            entries = updated; draft = nil
            if suggest && !remove {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if self.session === session { filling = entry }
                }
            }
        } catch { draft = nil; failure = true }
    }
}

private struct AvLoginEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: AvLogin
    let existing: Bool
    let canFill: Bool
    let commit: (AvLogin, Bool, Bool) -> Void
    private var score: Int {
        let value = entry.password
        guard value.count >= 8, Set(value).count > 4 else { return 0 }
        return min(3, 1 + (value.count >= 12 ? 1 : 0) + (value.count >= 16 && Set(value).count >= 10 ? 1 : 0))
    }
    @State private var reveal = false
    @State private var confirm = false
    @State private var saving = false
    @State private var checking = false
    private func verify(_ action: @escaping () -> Void) {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            defer { checking = false }
            if (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Access this password")) == true { action() }
        }
    }
    private func copy(_ text: String) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)])
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Website", text: $entry.site)
                TextField("Username", text: $entry.username)
                if reveal { TextField("Password", text: $entry.password) }
                else { SecureField("Password", text: $entry.password) }
                if !entry.password.isEmpty {
                    ProgressView(value: Double(score + 1), total: 4) {
                        Text("Estimated strength · " + ["Weak","Fair","Good","Strong"][score])
                    }.tint(score < 2 ? .orange : .green)
                }
                Button(reveal ? "Hide password" : "Reveal password") {
                    if reveal { reveal = false } else { verify { reveal = true } }
                }
                Button("Copy username") { copy(entry.username) }
                Button("Copy password for 30 seconds") { verify { copy(entry.password) } }
                Button("Generate 24 Characters") {
                    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!@#$%+-_")
                    entry.password = String((0..<24).map { _ in alphabet.randomElement()! })
                }
                if existing { Button("Delete Login", role: .destructive) { confirm = true } }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(existing ? "Edit Login" : "New Login")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { saving = true }.disabled(entry.site.isEmpty || entry.password.isEmpty) }
            }
             .confirmationDialog(existing ? "Update this login?" : "Save to Avenger Vault?", isPresented: $saving, titleVisibility: .visible) {
                Button(existing ? "Update password" : "Save password") { commit(entry, false, false) }
                if canFill { Button("Save and review fill") { commit(entry, false, true) } }
                Button("Not now", role: .cancel) {}
            }
            .confirmationDialog("Delete this login?", isPresented: $confirm) { Button("Delete", role: .destructive) { commit(entry, true, false) } }
        }
    }
}

struct AvFilesGate<Content: View>: View {
    @ObservedObject private var lock = AvLock.shared
    @State private var open = false
    let content: () -> Content
    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }
    var body: some View {
        Group {
            if open || !lock.protectFiles { content() }
            else {
                VStack(spacing: 16) {
                    Image(systemName: "lock.shield").font(.largeTitle)
                    Button("Unlock Downloads") { lock.authorize("Open Downloads") { open = true } }.buttonStyle(.borderedProminent)
                }
            }
        }.onAppear { lock.filesVisible += 1 }
        .onDisappear { lock.filesVisible = max(0,lock.filesVisible-1) }
        .onChange(of: lock.protectFiles) { _ in open = false }
    }
}
