import SwiftUI
import PhotosUI
import ImageIO

enum AvTheme: String, CaseIterable {
    case glass = "Liquid Glass", black = "AMOLED Black", navy = "Midnight Blue"
    case red = "Avenger Red", aurora = "Aurora", minimal = "Minimal"

    var accent: Color {
        switch self {
        case .red: return .red
        case .navy: return .cyan
        case .aurora: return .purple
        case .minimal, .black: return .primary
        case .glass: return Color(red: 0, green: 0.66, blue: 0.61)
        }
    }

    @ViewBuilder var surface: some View {
        switch self {
        case .glass: Rectangle().fill(.regularMaterial)
        case .black: Color.black
        case .navy: Color(red: 0.04, green: 0.12, blue: 0.24)
        case .red: Color(red: 0.18, green: 0.025, blue: 0.05)
        case .aurora: LinearGradient(colors: [.indigo, .purple], startPoint: .leading, endPoint: .trailing)
        case .minimal: Color(uiColor: .secondarySystemBackground)
        }
    }

    var darkControls: Bool { self != .glass && self != .minimal }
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
    @AppStorage("home.wall") private var wall = "Ridges"
    @ObservedObject private var photo = AvPhotoWallpaper.shared
    let choice: String?
    init(choice: String? = nil) { self.choice = choice }
    var body: some View {
        GeometryReader { geo in
            Group {
                switch choice ?? wall {
                case "Ocean": LinearGradient(colors: [.cyan, .indigo, .black], startPoint: .topLeading, endPoint: .bottom)
                case "Dusk": LinearGradient(colors: [.pink, .purple, .black], startPoint: .topTrailing, endPoint: .bottomLeading)
                case "Black": Color.black
                case "Photo":
                    if let image = photo.image { Image(uiImage: image).resizable().scaledToFill() }
                    else { Color.black }
                default: Image("Ridges").resizable().scaledToFill()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height).clipped()
            .overlay(LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0.48), .black.opacity(0.2)], startPoint: .top, endPoint: .bottom))
        }
    }
}

struct AvCustomize: View {
    @Environment(\.dismiss) private var dismiss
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

    var body: some View {
        NavigationStack {
            Form {
                Section("Wallpaper") { gallery }
                Section("Appearance") {
                    Picker("Theme", selection: $theme) {
                        ForEach(AvTheme.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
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
                Section("Address bar") {
                    Picker("Position", selection: $top) {
                        Text("Top").tag(true)
                        Text("Bottom").tag(false)
                    }.pickerStyle(.segmented)
                }
            }
            .navigationTitle("Customize").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(importing) }
            .interactiveDismissDisabled(importing)
            .alert("Couldn’t load this photo", isPresented: $failed) { Button("OK") {} }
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
                ForEach(["Ridges", "Ocean", "Dusk", "Black"] + (photo.image == nil ? [] : ["Photo"]), id: \.self) { name in
                    Button { wall = name } label: {
                        AvHomeBackdrop(choice: name).frame(width: 62, height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(wall == name ? Color.teal : .clear, lineWidth: 3))
                    }.accessibilityLabel(name).accessibilityValue(wall == name ? "Selected" : "")
                }
            }.buttonStyle(.plain).disabled(importing)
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
