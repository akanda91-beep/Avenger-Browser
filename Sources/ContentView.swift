import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var tabManager = TabManager()
    @State private var showTabSwitcher = false

    var body: some View {
        ActiveBrowserView(
            tab: tabManager.activeTab,
            tabManager: tabManager,
            showTabSwitcher: $showTabSwitcher
        )
        .fullScreenCover(isPresented: $showTabSwitcher) {
            ChromeTabSwitcherView(
                tabManager: tabManager,
                isPresented: $showTabSwitcher
            )
        }
    }
}

// Observes the active tab directly so URL, progress, and buttons update live
struct ActiveBrowserView: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var tabManager: TabManager
    @Binding var showTabSwitcher: Bool

    @State private var addressText: String = ""
    @State private var isEditingAddress: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // Full-Screen Desktop WebView
            WebViewContainer(webView: tab.webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onTapGesture {
                    if isEditingAddress {
                        cancelEditing()
                    }
                }

            // Safari-Style Bottom Bar (Frosted Glass)
            VStack(spacing: 0) {
                // Thin Safari Loading Progress Line
                if tab.isLoading {
                    ProgressView(value: max(tab.progress, 0.08))
                        .progressViewStyle(.linear)
                        .tint(.blue)
                        .frame(height: 2)
                } else {
                    Divider()
                }

                // Floating Safari Address Pill
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: addressLeadingIcon)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(isHTTPS ? .secondary : .blue)

                        SmartAddressField(
                            text: $addressText,
                            isEditing: $isEditingAddress,
                            placeholder: "Search Google or enter website",
                            onSubmit: { submitted in
                                tab.load(input: submitted)
                            }
                        )
                        .frame(height: 36)

                        // Cross (X) Button at Rightmost of Link Field to Clear & Type New
                        if !addressText.isEmpty {
                            Button(action: {
                                addressText = ""
                                isEditingAddress = true
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear link")
                        }

                        // Reload / Stop Button inside Pill when not actively typing
                        if !isEditingAddress {
                            Button(action: {
                                tab.reloadOrStop()
                            }) {
                                Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.primary)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tab.isLoading ? "Stop" : "Reload")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Color(.secondarySystemBackground).opacity(0.95))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(
                                isEditingAddress ? Color.blue.opacity(0.6) : Color.primary.opacity(0.08),
                                lineWidth: 1
                            )
                    )
                    .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)

                    if isEditingAddress {
                        Button("Cancel") {
                            cancelEditing()
                        }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.blue)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, isEditingAddress ? 10 : 8)
                .animation(.easeInOut(duration: 0.18), value: isEditingAddress)

                // Safari-Style Bottom Navigation Toolbar (hidden while keyboard is up)
                if !isEditingAddress {
                    HStack {
                        // Back
                        Button(action: { tab.goBack() }) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 19, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .disabled(!tab.canGoBack)

                        // Forward
                        Button(action: { tab.goForward() }) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 19, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .disabled(!tab.canGoForward)

                        // Home Button
                        Button(action: { tab.goHome() }) {
                            Image(systemName: "house")
                                .font(.system(size: 18, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .accessibilityLabel("Home")

                        // Quick New Tab (+)
                        Button(action: {
                            tabManager.openNewTab()
                        }) {
                            Image(systemName: "plus")
                                .font(.system(size: 20, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .accessibilityLabel("New Tab")

                        // Chrome-Style Tab Count Button ([ 1 ])
                        Button(action: {
                            tab.captureSnapshot()
                            showTabSwitcher = true
                        }) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.primary, lineWidth: 1.8)
                                    .frame(width: 24, height: 24)
                                Text(tabManager.tabs.count > 99 ? ":D" : "\(tabManager.tabs.count)")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundColor(.primary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .accessibilityLabel("Show Tabs")
                    }
                    .foregroundColor(.primary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
            }
            .background(.ultraThinMaterial)
        }
        .onAppear {
            addressText = tab.urlString
        }
        .onChange(of: tab.id) { _ in
            isEditingAddress = false
            addressText = tab.urlString
        }
        .onChange(of: tab.urlString) { newURL in
            if !isEditingAddress {
                addressText = newURL
            }
        }
    }

    private var isHTTPS: Bool {
        tab.urlString.lowercased().hasPrefix("https://")
    }

    private var addressLeadingIcon: String {
        if isEditingAddress { return "magnifyingglass" }
        return isHTTPS ? "lock.fill" : "globe"
    }

    private func cancelEditing() {
        isEditingAddress = false
        addressText = tab.urlString
    }
}

// Custom UITextField that automatically selects the entire URL when tapped
struct SmartAddressField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isEditing: Bool
    var placeholder: String
    var onSubmit: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let textField = UITextField(frame: .zero)
        textField.delegate = context.coordinator
        textField.placeholder = placeholder
        textField.font = .systemFont(ofSize: 15)
        textField.textColor = .label
        textField.keyboardType = .webSearch
        textField.returnKeyType = .go
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        textField.spellCheckingType = .no
        textField.smartQuotesType = .no
        textField.smartDashesType = .no
        textField.clearButtonMode = .never
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged
        )
        return textField
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self

        if uiView.text != text {
            uiView.text = text
        }

        if isEditing && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isEditing && uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SmartAddressField

        init(_ parent: SmartAddressField) {
            self.parent = parent
        }

        @objc func textDidChange(_ textField: UITextField) {
            parent.text = textField.text ?? ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                self.parent.isEditing = true
                // Highlight the full URL immediately on tap so typing/pasting replaces it
                let start = textField.beginningOfDocument
                let end = textField.endOfDocument
                textField.selectedTextRange = textField.textRange(from: start, to: end)
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                self.parent.isEditing = false
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            let value = textField.text ?? ""
            textField.resignFirstResponder()
            DispatchQueue.main.async {
                self.parent.isEditing = false
                self.parent.onSubmit(value)
            }
            return true
        }
    }
}

// Chrome-Style Multi-Tab Grid Switcher
struct ChromeTabSwitcherView: View {
    @ObservedObject var tabManager: TabManager
    @Binding var isPresented: Bool

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(tabManager.tabs) { tab in
                            TabCardView(
                                tab: tab,
                                isActive: tab.id == tabManager.activeTabID,
                                onSelect: {
                                    tabManager.selectTab(tab)
                                    isPresented = false
                                },
                                onClose: {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        tabManager.closeTab(tab)
                                    }
                                }
                            )
                        }
                    }
                    .padding(14)
                }
                .background(Color(.systemGroupedBackground))

                // Bottom Tab Switcher Bar
                HStack {
                    Button(action: {
                        tabManager.openNewTab()
                        isPresented = false
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                            Text("New Tab")
                                .font(.system(size: 15, weight: .semibold))
                        }
                    }

                    Spacer()

                    Text("\(tabManager.tabs.count) \(tabManager.tabs.count == 1 ? "Tab" : "Tabs")")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.secondary)

                    Spacer()

                    Button("Done") {
                        isPresented = false
                    }
                    .font(.system(size: 16, weight: .semibold))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
            }
            .navigationTitle("Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Close All", role: .destructive) {
                        tabManager.closeAllTabs()
                    }
                    .foregroundColor(.red)
                }
            }
        }
    }
}

struct TabCardView: View {
    @ObservedObject var tab: BrowserTab
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Card Header (Page Title + Close X)
            HStack(spacing: 6) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 11))
                    .foregroundColor(isActive ? .blue : .secondary)

                Text(tab.title.isEmpty ? "New Tab" : tab.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .foregroundColor(.primary)

                Spacer(minLength: 4)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary)
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground))

            Divider()

            // Webpage Snapshot Preview
            ZStack {
                Color(.systemBackground)
                if let snapshot = tab.snapshot {
                    Image(uiImage: snapshot)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 170)
                        .clipped()
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "globe")
                            .font(.system(size: 26))
                            .foregroundColor(.secondary.opacity(0.6))
                        Text(URL(string: tab.urlString)?.host ?? "google.com")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                    }
                }
            }
            .frame(height: 170)
            .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isActive ? Color.blue : Color.primary.opacity(0.12), lineWidth: isActive ? 2.5 : 1)
        )
        .shadow(color: Color.black.opacity(0.10), radius: 6, x: 0, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture(perform: onSelect)
    }
}
