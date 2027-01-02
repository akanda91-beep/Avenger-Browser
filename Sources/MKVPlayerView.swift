import SwiftUI
import UIKit
import AVFoundation
import VLCKit
import MediaPlayer
import UniformTypeIdentifiers

final class VLCPlayerController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    @Published var isPlaying = false
    @Published var isBuffering = true
    @Published var hasError = false
    @Published var position: Float = 0
    @Published var currentTimeText = "00:00"
    @Published var durationText = "--:--"
    struct Track: Identifiable { let id: Int32; let name: String }
    @Published var audioTracks: [Track] = []
    @Published var subtitleTracks: [Track] = []
    @Published var selectedAudioID: Int32 = -1
    @Published var selectedSubtitleID: Int32 = -1

    @Published var finished = false
    @Published var seconds: Double = 0
    var duration: Double { Double(totalDurationMs) / 1000 }
    let player = VLCMediaPlayer()
    weak var surface: AvSurface?
    @Published var floating = false
    private var appliedLanguage = false
    private var commands: [(MPRemoteCommand, Any)] = []
    private var lastTick = -1
    private var active = false

    func togglePiP() -> Bool {
        guard let window = surface?.windowController else { return false }
        if floating { window.stopPictureInPicture() } else { window.startPictureInPicture() }
        return true
    }

    private func remote(_ command: MPRemoteCommand, _ action: @escaping (VLCPlayerController) -> Void) {
        let token = command.addTarget { [weak self] _ in
            DispatchQueue.main.async { if let self, self.active { action(self) } }
            return .success
        }
        commands.append((command, token))
    }

    private func publishPlayback() {
        guard active else { return }
        surface?.windowController?.invalidatePlaybackState()
        guard !commands.isEmpty else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Avenger Video",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: seconds,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? player.rate : 0
        ]
    }
    private var isScrubbing = false
    private var totalDurationMs: Int32 = 0

    override init() {
        super.init()
        player.delegate = self
    }

    func load(url: URL) {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        hasError = false
        isBuffering = true
        active = true
        player.delegate = self
        let center = MPRemoteCommandCenter.shared()
        remote(center.playCommand) { $0.player.play() }
        remote(center.pauseCommand) { $0.player.pause() }
        remote(center.togglePlayPauseCommand) { $0.togglePlayPause() }
        remote(center.skipForwardCommand) { $0.skip(seconds: 15) }
        remote(center.skipBackwardCommand) { $0.skip(seconds: -15) }
        player.media = VLCMedia(url: url)
        player.play()
    }

    func togglePlayPause() {
        if player.isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    func skip(seconds: Int32) {
        if seconds >= 0 {
            player.jumpForward(Double(seconds))
        } else {
            player.jumpBackward(Double(abs(seconds)))
        }
    }

    func beginScrubbing() {
        isScrubbing = true
    }

    func scrub(to newPosition: Float) {
        let clamped = min(max(newPosition, 0), 1)
        position = clamped
        if totalDurationMs > 0 {
            currentTimeText = Self.formatTime(milliseconds: Int32(Float(totalDurationMs) * clamped))
        }
    }

    func endScrubbing(at newPosition: Float) {
        player.position = Double(min(max(newPosition, 0), 1))
        isScrubbing = false
    }

    func selectAudioTrack(_ id: Int32) {
        let tracks = player.audioTracks
        guard tracks.indices.contains(Int(id)) else { return }
        tracks[Int(id)].isSelectedExclusively = true
        selectedAudioID = id
    }

    func selectSubtitleTrack(_ id: Int32) {
        let tracks = player.textTracks
        if id == -1 { tracks.forEach { $0.isSelected = false } }
        else if tracks.indices.contains(Int(id)) { tracks[Int(id)].isSelectedExclusively = true }
        else { return }
        selectedSubtitleID = id
    }

    func stop() {
        active = false
        surface?.windowController?.stopPictureInPicture()
        for (command, token) in commands { command.removeTarget(token) }
        commands.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        player.delegate = nil
        player.stop()
        player.drawable = nil
        isPlaying = false
    }

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        DispatchQueue.main.async {
            guard self.active else { return }
            let state = newState
            self.isPlaying = (state == .playing)
            self.isBuffering = (state == .opening)
            self.hasError = (state == .error)
            self.finished = state == .stopped && self.position > 0.98
            self.publishPlayback()
            if state == .playing {
                self.refreshTracks()
            }
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            guard !self.isScrubbing else { return }
            let mediaRef: VLCMedia? = self.player.media
            let lengthObj: VLCTime? = mediaRef?.length
            let timeObj: VLCTime? = self.player.time

            if let lenMs = lengthObj?.intValue, lenMs > 0 {
                self.totalDurationMs = lenMs
                self.durationText = Self.formatTime(milliseconds: lenMs)
            }
            if let curMs = timeObj?.intValue, curMs >= 0 {
                self.seconds = Double(curMs) / 1000
                self.currentTimeText = Self.formatTime(milliseconds: curMs)
            }
            self.position = Float(self.player.position)
            if Int(self.seconds) != self.lastTick {
                self.lastTick = Int(self.seconds)
                if self.audioTracks.isEmpty && self.lastTick < 8 { self.refreshTracks() }
                self.publishPlayback()
            }
        }
    }

    private func refreshTracks() {
        let audio = player.audioTracks, subs = player.textTracks
        audioTracks = audio.enumerated().map { Track(id: Int32($0.offset), name: $0.element.trackName) }
        subtitleTracks = subs.enumerated().map { Track(id: Int32($0.offset), name: $0.element.trackName) }
        selectedAudioID = Int32(audio.firstIndex { $0.isSelected } ?? -1)
        selectedSubtitleID = Int32(subs.firstIndex { $0.isSelected } ?? -1)
        if !appliedLanguage, !audio.isEmpty {
            appliedLanguage = true
            let language = UserDefaults.standard.string(forKey: "cinema.language") ?? ""
            if !language.isEmpty, let match = audioTracks.first(where: { $0.name.localizedCaseInsensitiveContains(language) }) {
                selectAudioTrack(match.id)
            }
        }
    }

    static func formatTime(milliseconds: Int32) -> String {
        let totalSeconds = max(0, Int(milliseconds) / 1000)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }
}

struct VLCVideoSurface: UIViewRepresentable {
    @ObservedObject var controller: VLCPlayerController

    func makeUIView(context: Context) -> UIView {
        let view = AvSurface()
        view.engine = controller.player
        controller.surface = view
        view.changed = { [weak controller] in controller?.floating = $0 }
        view.backgroundColor = .black
        controller.player.drawable = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if controller.player.drawable as? UIView !== uiView {
            controller.player.drawable = uiView
        }
    }
}

private struct AvCue {
    let start: Double
    let end: Double
    let text: String

    static func read(_ url: URL) throws -> [Self] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: 4_000_001), data.count <= 4_000_000,
              let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        func stamp(_ string: String) -> Double? {
            guard let token = string.split(separator: " ").first else { return nil }
            let parts = token.replacingOccurrences(of: ",", with: ".").split(separator: ":")
            guard (2...3).contains(parts.count) else { return nil }
            var value = 0.0
            for part in parts {
                guard let n = Double(part), n.isFinite, n >= 0 else { return nil }
                value = value * 60 + n
            }
            return value
        }
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        let cues: [Self] = blocks.compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let pair = lines[i].components(separatedBy: "-->")
            guard pair.count == 2, let a = stamp(pair[0]), let b = stamp(pair[1]), b > a else { return nil }
            let words = lines.dropFirst(i + 1).joined(separator: "\n")
            return Self(start: a, end: b, text: words.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
        }
        guard !cues.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return cues.sorted { $0.start < $1.start }
    }
}

struct AvCinema: View {
    let url: URL
    let native: ((Double) -> Void)?
    let next: () -> Void
    var queue: [URL] = []
    var reorder: (([URL]) -> Void)? = nil
    private var queueOrder: [URL] { queue }
    var choose: ((URL) -> Void)? = nil
    @AppStorage("cinema.background") private var background = false
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = VLCPlayerController()
    @AppStorage("cinema.resume") private var remember = true
    @AppStorage("cinema.next") private var autoplay = false
    @AppStorage("cinema.font") private var font = 19.0
    @AppStorage("cinema.yellow") private var yellow = false
    @State private var visible = true
    @State private var locked = false
    @State private var settings = false
    @State private var importing = false
    @State private var badFile = false
    @State private var cues: [AvCue] = []
    @State private var external = false
    @State private var delay = 0.0
    @State private var sleepMinutes = 0
    @State private var rate: Float = 1
    @AppStorage("cinema.rate") private var defaultRate = 1.0
    @AppStorage("cinema.language") private var language = ""
    @AppStorage("cinema.autoPiP") private var automatic = false
    @State private var pipUnavailable = false
    @State private var boost = false
    @State private var fit = "Fit"
    @State private var zoom: CGFloat = 1
    @State private var originalBrightness: CGFloat?
    @State private var dragBase: CGFloat?
    @State private var horizontal = false
    @State private var message = ""
    @Environment(\.scenePhase) private var phase
    @State private var restored = false
    @State private var checkpoint = 0
    @State private var hide: DispatchWorkItem?
    private var key: String { "cinema.position." + url.lastPathComponent }

    private var caption: String {
        guard external else { return "" }
        let time = model.seconds - delay
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 && cues[lo - 1].end > time ? cues[lo - 1].text : ""
    }

    private func savePosition() {
        guard remember, restored, !model.finished, model.duration > 0, model.seconds < model.duration - 3 else {
            if !remember || model.finished || (model.duration > 0 && model.seconds >= model.duration - 3) {
                UserDefaults.standard.removeObject(forKey: key)
            }
            return
        }
        UserDefaults.standard.set(model.seconds, forKey: key)
    }

    private func updateTime() {
        guard model.duration > 0 else { return }
        if !restored {
            restored = true
            let seconds = UserDefaults.standard.double(forKey: key)
            if remember && seconds > 3 && seconds < model.duration - 3 {
                model.endScrubbing(at: Float(seconds / model.duration))
                return
            }
        }
        if abs(Int(model.seconds) - checkpoint) >= 10 {
            checkpoint = Int(model.seconds)
            savePosition()
        }
    }

    private func reveal() {
        hide?.cancel()
        visible = true
        guard model.isPlaying, !settings else { return }
        let work = DispatchWorkItem { visible = false }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func scale(_ size: CGSize) -> CGFloat {
        let video = model.player.videoSize
        guard video.width > 0, video.height > 0, size.height > 0, size.width > 0 else { return zoom }
        let factor = min(size.width / video.width, size.height / video.height)
        if fit == "Original" { return zoom / (factor * UIScreen.main.scale) }
        if fit == "Fill" { return zoom * max(size.width / video.width, size.height / video.height) / factor }
        return zoom
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                VLCVideoSurface(controller: model).scaleEffect(scale(geo.size)).allowsHitTesting(false)
                gestures(geo.size)
                if !caption.isEmpty {
                    VStack {
                        Spacer()
                        Text(caption).font(.system(size: font, weight: .semibold))
                            .multilineTextAlignment(.center).foregroundColor(yellow ? .yellow : .white)
                            .padding(5).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    }.padding(.bottom, visible && !locked ? 116 : 28).allowsHitTesting(false)
                }
                if model.hasError { Text(FileManager.default.fileExists(atPath: url.path) ? "VLC could not decode this file. It may be incomplete or use an unsupported codec. Check the download or extract it first if it is an archive." : "This file is missing. Check Files or download it again.").multilineTextAlignment(.center).padding().background(.black.opacity(0.8)) }
                else if model.isBuffering { ProgressView().tint(.white).allowsHitTesting(false) }
                if locked {
                    VStack { HStack { Spacer(); Button { locked = false; reveal() } label: { Image(systemName: "lock.fill").padding() }.accessibilityLabel("Unlock") }; Spacer() }
                } else if visible { controls }
                if !message.isEmpty || boost {
                    Text(boost ? "2×" : message).padding(10).background(.ultraThinMaterial, in: Capsule()).offset(y: -65).allowsHitTesting(false)
                }
            }.clipped().foregroundColor(.white)
        }
        .preferredColorScheme(.dark).interactiveDismissDisabled(locked)
        .onAppear {
            rate = Float(defaultRate)
            model.load(url: url)
            model.player.rate = rate
        }
        .alert("Picture in Picture is unavailable for this video. Try again after playback starts.", isPresented: $pipUnavailable) { Button("OK") {} }
        .task(id: sleepMinutes) {
            guard sleepMinutes > 0 else { return }
            do { try await Task.sleep(nanoseconds: UInt64(sleepMinutes) * 60_000_000_000) } catch { return }
            if model.player.isPlaying { model.player.pause() }
            sleepMinutes = 0
        }
        .onDisappear {
            hide?.cancel()
            savePosition()
            model.stop()
            if let originalBrightness { UIScreen.main.brightness = originalBrightness }
        }
        .onChange(of: phase) { state in
            if state == .background && automatic && !model.floating && model.player.isPlaying && model.togglePiP() { savePosition(); return }
            if state == .background && !model.floating && !background && model.player.isPlaying { model.player.pause() }
            if state != .active {
                savePosition()
                if boost { model.player.rate = rate; boost = false }
                if let originalBrightness { UIScreen.main.brightness = originalBrightness; self.originalBrightness = nil }
            }
        }
        .onChange(of: model.seconds) { _ in updateTime() }
        .onChange(of: model.isPlaying) { _ in reveal() }
        .onChange(of: model.finished) { ended in
            if ended {
                UserDefaults.standard.removeObject(forKey: key)
                if autoplay { next() } else { locked = false; reveal() }
            }
        }
        .sheet(isPresented: $settings, onDismiss: { reveal() }) { options.presentationDetents([.medium,.large]).presentationDragIndicator(.visible) }
    }

    private func gestures(_ size: CGSize) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture(count: 2, coordinateSpace: .local) { point in
                model.skip(seconds: point.x < size.width / 2 ? -10 : 10)
                reveal()
            }
            .onTapGesture { if visible { visible = false } else { reveal() } }
            .simultaneousGesture(MagnificationGesture().onEnded { value in zoom = min(4, max(1, zoom * value)) })
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 10)
                .onEnded { _ in boost = true; model.player.rate = 2 })
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { value in
                let dx = value.translation.width, dy = value.translation.height
                guard !boost, max(abs(dx), abs(dy)) > 12 else { return }
                let left = value.startLocation.x < size.width / 2
                let audio: VLCAudio? = model.player.audio
                if dragBase == nil {
                    horizontal = abs(dx) > abs(dy)
                    if horizontal { dragBase = CGFloat(model.position); model.beginScrubbing() }
                    else if left {
                        if originalBrightness == nil { originalBrightness = UIScreen.main.brightness }
                        dragBase = UIScreen.main.brightness
                    } else { dragBase = CGFloat(audio?.volume ?? 100) / 100 }
                }
                let base = dragBase ?? 0
                if horizontal {
                    model.scrub(to: Float(base + dx / max(1, size.width)))
                    message = model.currentTimeText
                } else {
                    let level = min(1, max(0, base - dy / max(1, size.height * 0.65)))
                    if left { UIScreen.main.brightness = max(0.01, level) }
                    else { audio?.volume = Int32(level * 100) }
                    message = (left ? "Brightness " : "Volume ") + String(Int(level * 100)) + "%"
                }
            }.onEnded { _ in
                if boost { model.player.rate = rate; boost = false }
                if horizontal && dragBase != nil { model.endScrubbing(at: model.position) }
                dragBase = nil
                message = ""
            })
            .allowsHitTesting(!locked)
    }

    private var controls: some View {
        ZStack {
            HStack(spacing: 32) {
                Button { model.skip(seconds: -10); reveal() } label: { Image(systemName: "gobackward.10") }
                Button { model.togglePlayPause(); reveal() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 70, height: 70).background(.ultraThinMaterial, in: Circle())
                }
                Button { model.skip(seconds: 10); reveal() } label: { Image(systemName: "goforward.10") }
            }.font(.title).shadow(radius: 4)
            VStack {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }
                    Spacer()
                    Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { settings = true } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                }.padding(.horizontal).background(.black.opacity(0.36))
                Spacer()
                VStack(spacing: 3) {
                    Slider(value: Binding(get: { model.position }, set: { model.scrub(to: $0) }), in: 0...1) { active in
                        if active { hide?.cancel(); model.beginScrubbing() }
                        else { model.endScrubbing(at: model.position); reveal() }
                    }.tint(.teal)
                    HStack { Text(model.currentTimeText); Spacer(); Text(model.durationText) }
                        .font(.caption.monospacedDigit())
                    HStack {
                        Button { locked = true } label: { Image(systemName: "lock") }.accessibilityLabel("Lock controls")
                        Spacer()
                        Button(String(format: "%g×", Double(rate))) { settings = true }
                        Spacer()
                        Button { settings = true } label: { Image(systemName: "captions.bubble") }
                        Spacer()
                Button { pipUnavailable = !model.togglePiP() } label: {
                    Image(systemName: model.floating ? "pip.exit" : "pip.enter")
                }.accessibilityLabel("Picture in Picture")
                        Spacer()
                        Button { fit = fit == "Fit" ? "Fill" : "Fit"; zoom = 1; reveal() } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }
                    }.frame(height: 44).font(.headline)
                }.padding(.horizontal, 20).background(.black.opacity(0.52))
            }
        }
    }

    private var options: some View {
        NavigationStack {
            Form {
                Section("Up Next") {
                    if let choose, !queue.isEmpty {
                        NavigationLink("Playlist · \(queue.count)") {
                            List {
                                ForEach(queueOrder, id: \.self) { video in
                                    Button { settings = false; choose(video) } label: {
                                        Label(video.lastPathComponent, systemImage: video == url ? "play.circle.fill" : "film")
                                    }.disabled(video == url)
                                }.onMove { from, to in var order = queueOrder; order.move(fromOffsets: from, toOffset: to); reorder?(order) }
                            }.navigationTitle("Playlist").toolbar { EditButton() }
                        }
                    }
                    Toggle("Continue audio in background", isOn: $background)
                Toggle("Automatic Picture in Picture", isOn: $automatic)
                Picker("Preferred audio", selection: $language) {
                    Text("File default").tag("")
                    ForEach(["English","Hindi","Punjabi","Tamil","Telugu","Spanish","French"], id: \.self) { Text($0).tag($0) }
                }
                Button("Use current speed for future videos") { defaultRate = Double(rate) }
                }
                Picker("Sleep Timer", selection: $sleepMinutes) {
                    Text("Off").tag(0)
                    ForEach([10, 20, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                Picker("Speed", selection: $rate) {
                    ForEach([Float(0.25), 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3], id: \.self) { speed in
                        Text(String(format: "%g×", Double(speed))).tag(speed)
                    }
                }.onChange(of: rate) { model.player.rate = $0 }
                trackOptions
                Section {
                    Picker("Screen fit", selection: $fit) {
                        ForEach(["Fit", "Fill", "Original"], id: \.self) { Text($0) }
                    }.onChange(of: fit) { _ in zoom = 1 }
                    Toggle("Resume playback", isOn: $remember).onChange(of: remember) { enabled in
                        if !enabled { UserDefaults.standard.removeObject(forKey: key) }
                    }
                    Toggle("Play next video", isOn: $autoplay)
                    if let native {
                        Button("Open in iOS Player · PiP") { settings = false; native(model.seconds) }
                    }
                }
                Section("Gestures") {
                    Text("Double-tap either side to skip 10 seconds. Drag horizontally to seek.")
                    Text("Swipe up or down on the left for brightness or the right for player volume.")
                    Text("Pinch to zoom. Hold for 2× speed.")
                }.font(.subheadline)
            }.tint(.teal)
            .navigationTitle("Playback options").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { settings = false } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "srt") ?? .plainText, UTType(filenameExtension: "vtt") ?? .plainText]) { result in
            guard case .success(let url) = result else { return }
            Task { @MainActor in
                do {
                    cues = try await Task.detached(priority: .userInitiated) { try AvCue.read(url) }.value
                    model.selectSubtitleTrack(-1)
                    external = true
                    delay = 0
                } catch { badFile = true }
            }
        }
        .alert("Choose a UTF-8 SRT or WebVTT file under 4 MB.", isPresented: $badFile) { Button("OK") {} }
    }

    private var trackOptions: some View {
        Section {
            if !model.audioTracks.isEmpty {
                Picker("Audio track", selection: Binding(get: { model.selectedAudioID }, set: { model.selectAudioTrack($0) })) {
                    ForEach(model.audioTracks, id: \.id) { track in Text(track.name).tag(track.id) }
                }
            }
            Menu {
                Button("Off") { external = false; model.selectSubtitleTrack(-1) }
                ForEach(model.subtitleTracks.filter { $0.id >= 0 }, id: \.id) { track in
                    Button(track.name) { external = false; model.selectSubtitleTrack(track.id) }
                }
                if !cues.isEmpty {
                    Button("Imported subtitles") { model.selectSubtitleTrack(-1); external = true }
                }
            } label: {
                HStack {
                    Text("Subtitles")
                    Spacer()
                    Text(external ? "Imported" : (model.subtitleTracks.first { $0.id == model.selectedSubtitleID }?.name ?? "Off"))
                        .foregroundColor(.secondary)
                }
            }
            Button("Import subtitles") { importing = true }
            if external {
                Stepper("Text size · \(Int(font))", value: $font, in: 12...36)
                Toggle("Yellow text", isOn: $yellow)
                Stepper(String(format: "Delay · %+.1f s", delay), value: $delay, in: -30...30, step: 0.1)
            }
        }
    }
}
