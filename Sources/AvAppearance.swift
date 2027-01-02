import SwiftUI
import PhotosUI
import ImageIO

enum AvTheme: String, CaseIterable {
    case glass = "Liquid Glass", black = "AMOLED Black", navy = "Midnight Blue"
    case red = "Avenger Red", aurora = "Aurora", minimal = "Minimal"

    // Retain legacy raw values so existing selections survive the update.
    case titanium = "Titanium", arctic = "Arctic", emerald = "Emerald", custom = "Custom"

    var title: String {
        switch self {
        case .black: return "Midnight"
        case .navy: return "Ocean"
        default: return rawValue
        }
    }

    var rgb: Int {
        switch self {
        case .glass, .custom: return 0x09B7BC
        case .black: return 0x91A3BB
        case .navy: return 0x0DAADB
        case .red: return 0xE63A51
        case .aurora: return 0x9853EF
        case .minimal: return 0x68727C
        case .titanium: return 0x7185A4
        case .arctic: return 0x297DCE
        case .emerald: return 0x10986D
        }
    }

    @ViewBuilder var surface: some View {
        switch self {
        case .glass: Rectangle().fill(.regularMaterial)
        case .black: Color.black
        case .navy: AvDesign.gradient(0x082040, 0x064768)
        case .red: AvDesign.gradient(0x410B20, 0x7E1B2C)
        case .aurora: AvDesign.gradient(0x332474, 0x702892)
        case .minimal: Color(uiColor: .secondarySystemBackground)
        case .titanium: AvDesign.gradient(0x303846, 0x525B67)
        case .arctic: AvDesign.gradient(0xFFFFFF, 0xDFEEFA)
        case .emerald: AvDesign.gradient(0x052D2D, 0x09513F)
        case .custom: AvCustomSurface()
        }
    }

    var darkControls: Bool { self != .glass && self != .minimal && self != .arctic }
    var ink: Color { self == .arctic ? Color(red: 0.05, green: 0.14, blue: 0.22) : (darkControls ? .white : .primary) }
}

enum AvDesign {
    static let card = RoundedRectangle(cornerRadius: 19, style: .continuous)
    static let tile = RoundedRectangle(cornerRadius: 10, style: .continuous)
    static let title = Font.system(.headline, design: .rounded)
    static let symbol = Font.system(.body, design: .rounded).weight(.medium)
    static let edge = LinearGradient(colors: [.white.opacity(0.36), .white.opacity(0.06), .white.opacity(0.19)], startPoint: .topLeading, endPoint: .bottomTrailing)

    static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255)/255, green: Double((rgb >> 8) & 255)/255, blue: Double(rgb & 255)/255)
    }

    static func gradient(_ first: Int, _ last: Int) -> LinearGradient {
        LinearGradient(colors: [color(first), color(last)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    // Keep the chosen hue, with separate contrast limits for light and dark surfaces.
    static func accent(_ rgb: Int, dark: Bool) -> Color {
        let r = Double((rgb >> 16) & 255)/255
        let g = Double((rgb >> 8) & 255)/255
        let b = Double(rgb & 255)/255
        let lightness = 0.2126*r + 0.7152*g + 0.0722*b
        let scale = dark ? min(1, 0.34 / max(0.001, 1-lightness)) : min(1, 0.37 / max(0.001, lightness))
        let lift = dark ? 1-scale : 0
        return Color(.sRGB, red: r*scale+lift, green: g*scale+lift, blue: b*scale+lift)
    }
}

struct AvPalette: DynamicProperty {
    init() {}
    @AppStorage("bar.theme") var theme = AvTheme.glass
    @AppStorage("av.design.accent") var customRGB = -1
    @Environment(\.colorScheme) private var scheme
    var rgb: Int { customRGB < 0 ? theme.rgb : customRGB }
    var accent: Color { AvDesign.accent(rgb, dark: scheme == .dark) }
    var onBar: Color { AvDesign.accent(rgb, dark: theme.darkControls || (theme != .arctic && scheme == .dark)) }
}

private struct AvCustomSurface: View {
    @AppStorage("av.design.accent") private var customRGB = -1
    var body: some View {
        ZStack {
            Color.black
            AvDesign.gradient(0x233044, customRGB < 0 ? AvTheme.custom.rgb : customRGB).opacity(0.42)
        }
    }
}

struct AvPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.74 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

// Always isolate decorative surfaces from buttons and gestures.
struct AvDockBackdrop: View {
    let theme: AvTheme
    var radius: CGFloat = 26
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if theme == .glass {
                if opaque || contrast == .increased {
                    shape.fill(Color(uiColor: .secondarySystemBackground))
                } else {
                    shape.fill(.regularMaterial)
                    shape.fill(LinearGradient(colors: [.white.opacity(0.11), .clear],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            } else {
                theme.surface.clipShape(shape)
            }
            shape.strokeBorder(AvDesign.edge, lineWidth: 0.9)
        }
        .shadow(color: .black.opacity(0.20), radius: 10, y: 4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct AvBarStyle: ViewModifier {
    let theme: AvTheme
    func body(content: Content) -> some View {
        content.background { AvDockBackdrop(theme: theme) }
    }
}

private final class AvPhotoWallpaper: ObservableObject {
    static let shared = AvPhotoWallpaper()
    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HomeWallpaper.jpg")
    @Published var image: UIImage?
    private init() {
        let path = Self.file.path
        DispatchQueue.global(qos: .utility).async {
            let saved = UIImage(contentsOfFile: path)
            DispatchQueue.main.async { if self.image == nil { self.image = saved } }
        }
    }

    static func store(_ data: Data) throws -> UIImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2200
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: thumb).jpegData(compressionQuality: 0.86),
              let result = UIImage(data: jpeg) else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: file, options: .atomic)
        return result
    }
}

struct AvHomeBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("home.night") private var night = "Same"
    @AppStorage("home.blur") private var blurAmount = 0.0
    @AppStorage("home.dim") private var dimAmount = 0.0
    @AppStorage("home.wall") private var wall = "Ridges"
    @ObservedObject private var photo = AvPhotoWallpaper.shared
    let choice: String?
    init(choice: String? = nil) { self.choice = choice }
    var body: some View {
        GeometryReader { geo in
            Group {
                switch choice ?? (scheme == .dark && night != "Same" ? night : wall) {
                case "Aurora": LinearGradient(colors: [.indigo,.mint,.black], startPoint: .topTrailing, endPoint: .bottomLeading)
                case "Alpine": Image("Ridges").resizable().scaledToFill().hueRotation(.degrees(155))
                case "Ocean": LinearGradient(colors: [.cyan, .indigo, .black], startPoint: .topLeading, endPoint: .bottom)
                case "Dusk": LinearGradient(colors: [.pink, .purple, .black], startPoint: .topTrailing, endPoint: .bottomLeading)
                case "Ember": LinearGradient(colors: [.orange,.red,.black], startPoint: .topLeading, endPoint: .bottomTrailing)
            case "Glacier": LinearGradient(colors: [.mint,.blue,.indigo], startPoint: .top, endPoint: .bottomTrailing)
            case "Forest": Image("Ridges").resizable().scaledToFill().hueRotation(.degrees(85)).brightness(-0.12)
            case "Black": Color.black
                case "Photo":
                    if let image = photo.image { Image(uiImage: image).resizable().scaledToFill() }
                    else { Color.black }
                default: Image("Ridges").resizable().scaledToFill()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height).clipped()
            .blur(radius: CGFloat(blurAmount), opaque: true)
            .overlay(Color.black.opacity(dimAmount).allowsHitTesting(false))
            .overlay(LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0.48), .black.opacity(0.2)], startPoint: .top, endPoint: .bottom))
        }
    }
}

struct AvCustomize: View {
    @AppStorage("home.night") private var night = "Same"
    @AppStorage("av.shortcut") private var shortcut = "Automatic"
    @AppStorage("bar.order") private var toolbarOrder = AvToolbar.standard
    @AppStorage("home.order") private var order = AvWidgets.standard
    @AppStorage("home.hidden") private var hidden = "Frequent|Recently Closed|Reading List"
    @Environment(\.dismiss) private var dismiss
    @AppStorage("home.blur") private var blurAmount = 0.0
    @AppStorage("home.dim") private var dimAmount = 0.0
    @AppStorage("home.wall") private var wall = "Ridges"
    @AppStorage("home.columns") private var columns = 4
    @AppStorage("home.clock") private var clock = false
    @AppStorage("home.recent") private var recent = true
    @AppStorage("home.downloads") private var downloads = false
    @AppStorage("bar.top") private var top = false
    @AppStorage("bar.theme") private var theme = AvTheme.glass
    @AppStorage("bar.mode") private var mode = "Auto"
    @ObservedObject private var photo = AvPhotoWallpaper.shared
    @State private var selection: PhotosPickerItem?
    @State private var importing = false
    @State private var failed = false
    @AppStorage("av.design.accent") private var customRGB = -1
    @AppStorage("av.design.haptics") private var haptics = true
    @Environment(\.colorScheme) private var scheme

    private var colorSelection: Binding<Color> {
        Binding(get: { AvDesign.color(customRGB < 0 ? theme.rgb : customRGB) }, set: { color in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
            guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &alpha) else { return }
            func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
            customRGB = (byte(r) << 16) | (byte(g) << 8) | byte(b)
        })
    }

    private var sample: some View {
        HStack {
            Image(systemName: "shield.lefthalf.filled").foregroundColor(AvDesign.accent(customRGB < 0 ? theme.rgb : customRGB, dark: theme.darkControls || (theme != .arctic && scheme == .dark)))
            Spacer()
            Text("example.com").font(.subheadline.weight(.medium))
            Spacer()
            Image(systemName: "arrow.clockwise")
        }
        .foregroundColor(theme.ink).padding(.horizontal, 16).frame(minHeight: 46)
        .modifier(AvBarStyle(theme: theme)).accessibilityElement(children: .ignore)
        .accessibilityLabel("Toolbar preview, \(theme.title)")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Wallpaper") {
                    Picker("Dark appearance", selection: $night) {
                        ForEach(["Same","Ridges","Ocean","Dusk","Black","Aurora","Alpine","Ember","Glacier","Forest"], id: \.self) { Text($0) }
                    }
                    gallery
                    Label("Blur", systemImage: "drop")
                    Slider(value: $blurAmount, in: 0...16).accessibilityLabel("Blur")
                    Label("Dimming", systemImage: "moon.fill")
                    Slider(value: $dimAmount, in: 0...0.7).accessibilityLabel("Dimming")
                    Button("Reset Wallpaper Effects") { dimAmount = 0; blurAmount = 0 }
                }
                Section("Appearance") {
                    sample
                    Picker("Theme", selection: $theme) {
                        ForEach(AvTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    ColorPicker("Accent color", selection: colorSelection, supportsOpacity: false)
                    if customRGB >= 0 { Button("Use theme accent") { customRGB = -1 } }
                    Toggle("Haptic feedback", isOn: $haptics)
                    Picker("Appearance", selection: $mode) {
                        ForEach(["Light", "Dark", "Auto"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                }
                Section("Favorites grid") {
                    Picker("Columns", selection: $columns) {
                        ForEach(3...5, id: \.self) { Text(String($0)).tag($0) }
                    }.pickerStyle(.segmented)
                }
                Section("Start page") {
                    Toggle("Continue Browsing", isOn: $recent)
                    Toggle("Downloads", isOn: $downloads)
                    Toggle("Clock", isOn: $clock)
                }
                Section("Homepage widgets") {
                    ForEach(AvWidgets.names(order), id: \.self) { name in
                        HStack {
                            if name == "Downloads" { Toggle(name, isOn: $downloads) }
                            else if name == "Continue Browsing" { Toggle(name, isOn: $recent) }
                            else {
                                Toggle(name, isOn: Binding(get: { !hidden.components(separatedBy: "|").contains(name) }, set: { on in
                                    var list = hidden.components(separatedBy: "|").filter { $0 != name && !$0.isEmpty }
                                    if !on { list.append(name) }
                                    hidden = list.joined(separator: "|")
                                }))
                            }
                            Button { move(name, -1) } label: { Image(systemName: "arrow.up") }.accessibilityLabel("Move up")
                            Button { move(name, 1) } label: { Image(systemName: "arrow.down") }.accessibilityLabel("Move down")
                        }.buttonStyle(.borderless)
                    }
                }
                Section("Customize toolbar") {
                    ForEach(AvToolbar.names(toolbarOrder), id: \.self) { slot in
                        HStack {
                            Text(slot)
                            Spacer()
                            Button { shift(slot, -1) } label: { Image(systemName: "arrow.left") }.accessibilityLabel("Move left")
                            Button { shift(slot, 1) } label: { Image(systemName: "arrow.right") }.accessibilityLabel("Move right")
                        }.buttonStyle(.borderless)
                    }
                    Button("Restore toolbar") { toolbarOrder = AvToolbar.standard; shortcut = "Automatic" }
                }
                Section("Address bar") {
                    Picker("Shortcut", selection: $shortcut) {
                        ForEach(["Automatic","New Tab","Downloads","Favorites","Settings","Voice Search"], id: \.self) { Text($0) }
                    }
                    Picker("Position", selection: $top) {
                        Text("Top").tag(true)
                        Text("Bottom").tag(false)
                    }.pickerStyle(.segmented)
                }
            }
            .tint(AvDesign.accent(customRGB < 0 ? theme.rgb : customRGB, dark: scheme == .dark))
            .navigationTitle("Customize").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(importing) }
            .interactiveDismissDisabled(importing)
            .alert("Couldn’t load this photo", isPresented: $failed) { Button("OK") {} }
        }
    }

    private func shift(_ name: String, _ delta: Int) {
        var buttons = AvToolbar.names(toolbarOrder)
        guard let i = buttons.firstIndex(of: name), buttons.indices.contains(i + delta) else { return }
        buttons.swapAt(i, i + delta)
        toolbarOrder = buttons.joined(separator: "|")
    }
    private func move(_ name: String, _ step: Int) {
        var names = AvWidgets.names(order)
        if let i = names.firstIndex(of: name), names.indices.contains(i + step) {
            names.swapAt(i, i + step)
            order = names.joined(separator: "|")
        }
    }
    private var gallery: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                PhotosPicker(selection: $selection, matching: .images) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.16))
                        if importing { ProgressView() } else { Image(systemName: "plus").font(.title2) }
                    }.frame(width: 62, height: 92)
                }.accessibilityLabel("Choose wallpaper from Photos")
                ForEach(["Ridges", "Ocean", "Dusk", "Black", "Aurora", "Alpine", "Ember", "Glacier", "Forest"] + (photo.image == nil ? [] : ["Photo"]), id: \.self) { name in
                    Button { wall = name } label: {
                        AvHomeBackdrop(choice: name).frame(width: 62, height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(wall == name ? AvDesign.accent(customRGB < 0 ? theme.rgb : customRGB, dark: scheme == .dark) : .clear, lineWidth: 3))
                    }.accessibilityLabel(name).accessibilityValue(wall == name ? "Selected" : "")
                }
            }.buttonStyle(AvPressStyle()).disabled(importing)
        }
        .onChange(of: selection) { item in
            guard let item else { return }
            importing = true
            Task { @MainActor in
                defer { importing = false; selection = nil }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { failed = true; return }
                    photo.image = try await Task.detached(priority: .userInitiated) { try AvPhotoWallpaper.store(data) }.value
                    wall = "Photo"
                } catch { failed = true }
            }
        }
    }
}

enum AvWidgets {
    static let standard = "Continue Browsing|Protection|Downloads|Reading List|Recently Closed|Frequent"
    static func names(_ order: String) -> [String] {
        let values = order.components(separatedBy: "|")
        let defaults = standard.components(separatedBy: "|")
        return values.count == defaults.count && Set(values) == Set(defaults) ? values : defaults
    }
}

enum AvToolbar {
    static let standard = "Back|Forward|Shortcut|Tabs|More"
    static func names(_ value: String) -> [String] {
        let buttons = value.components(separatedBy: "|")
        let defaults = standard.components(separatedBy: "|")
        return buttons.count == defaults.count && Set(buttons) == Set(defaults) ? buttons : defaults
    }
}
