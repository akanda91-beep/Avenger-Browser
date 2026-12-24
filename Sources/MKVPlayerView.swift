import SwiftUI
import UIKit
import AVFoundation
import VLCKitSPM

final class VLCPlayerController: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    @Published var isPlaying = false
    @Published var isBuffering = true
    @Published var hasError = false
    @Published var position: Float = 0
    @Published var currentTimeText = "00:00"
    @Published var durationText = "--:--"
    @Published var audioTracks: [(id: Int32, name: String)] = []
    @Published var subtitleTracks: [(id: Int32, name: String)] = []
    @Published var selectedAudioID: Int32 = -1
    @Published var selectedSubtitleID: Int32 = -1

    let player = VLCMediaPlayer()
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
            player.jumpForward(seconds)
        } else {
            player.jumpBackward(abs(seconds))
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
        player.position = min(max(newPosition, 0), 1)
        isScrubbing = false
    }

    func selectAudioTrack(_ id: Int32) {
        player.currentAudioTrackIndex = id
        selectedAudioID = id
    }

    func selectSubtitleTrack(_ id: Int32) {
        player.currentVideoSubTitleIndex = id
        selectedSubtitleID = id
    }

    func stop() {
        player.stop()
        isPlaying = false
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            let state = self.player.state
            self.isPlaying = (state == .playing)
            self.isBuffering = (state == .opening || state == .buffering)
            self.hasError = (state == .error)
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
                self.currentTimeText = Self.formatTime(milliseconds: curMs)
            }
            self.position = self.player.position
        }
    }

    private func refreshTracks() {
        let aNamesAny: Any? = player.audioTrackNames
        let aIDsAny: Any? = player.audioTrackIndexes
        let aNames = (aNamesAny as? [Any]) ?? []
        let aIDs = (aIDsAny as? [Any]) ?? []
        audioTracks = zip(aIDs, aNames).compactMap { rawID, rawName in
            guard let num = rawID as? NSNumber else { return nil }
            return (id: num.int32Value, name: String(describing: rawName))
        }
        selectedAudioID = player.currentAudioTrackIndex

        let sNamesAny: Any? = player.videoSubTitlesNames
        let sIDsAny: Any? = player.videoSubTitlesIndexes
        let sNames = (sNamesAny as? [Any]) ?? []
        let sIDs = (sIDsAny as? [Any]) ?? []
        subtitleTracks = zip(sIDs, sNames).compactMap { rawID, rawName in
            guard let num = rawID as? NSNumber else { return nil }
            return (id: num.int32Value, name: String(describing: rawName))
        }
        selectedSubtitleID = player.currentVideoSubTitleIndex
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
        let view = UIView()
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

struct MKVPlayerView: View {
    let url: URL
    let title: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = VLCPlayerController()
    @State private var showControls = true

    static let supportedExtensions: Set<String> = [
        "mkv", "avi", "flv", "wmv", "webm", "ts", "m2ts", "ogv", "vob"
    ]

    static func requiresVLC(for url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VLCVideoSurface(controller: controller)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                }

            if controller.isBuffering {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.4)
            }

            if controller.hasError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.yellow)
                    Text("Unable to play this video format.")
                        .foregroundStyle(.white)
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            }

            if showControls {
                VStack {
                    HStack(spacing: 12) {
                        Button {
                            controller.stop()
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .padding(10)
                                .background(.ultraThinMaterial, in: Circle())
                        }

                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Spacer()

                        if !controller.audioTracks.isEmpty {
                            Menu {
                                ForEach(controller.audioTracks, id: \.id) { track in
                                    Button {
                                        controller.selectAudioTrack(track.id)
                                    } label: {
                                        if track.id == controller.selectedAudioID {
                                            Label(track.name, systemImage: "checkmark")
                                        } else {
                                            Text(track.name)
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "speaker.wave.2")
                                    .foregroundStyle(.white)
                                    .padding(10)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                        }

                        if !controller.subtitleTracks.isEmpty {
                            Menu {
                                ForEach(controller.subtitleTracks, id: \.id) { track in
                                    Button {
                                        controller.selectSubtitleTrack(track.id)
                                    } label: {
                                        if track.id == controller.selectedSubtitleID {
                                            Label(track.name, systemImage: "checkmark")
                                        } else {
                                            Text(track.name)
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "captions.bubble")
                                    .foregroundStyle(.white)
                                    .padding(10)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                        }
                    }
                    .padding()

                    Spacer()

                    VStack(spacing: 12) {
                        HStack(spacing: 36) {
                            Button { controller.skip(seconds: -15) } label: {
                                Image(systemName: "gobackward.15")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                            }
                            Button { controller.togglePlayPause() } label: {
                                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(.white)
                            }
                            Button { controller.skip(seconds: 15) } label: {
                                Image(systemName: "goforward.15")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                            }
                        }

                        Slider(
                            value: Binding(
                                get: { Double(controller.position) },
                                set: { controller.scrub(to: Float($0)) }
                            ),
                            in: 0...1,
                            onEditingChanged: { editing in
                                if editing {
                                    controller.beginScrubbing()
                                } else {
                                    controller.endScrubbing(at: controller.position)
                                }
                            }
                        )
                        .tint(.cyan)

                        HStack {
                            Text(controller.currentTimeText)
                            Spacer()
                            Text(controller.durationText)
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding()
                    .background(.black.opacity(0.55))
                }
            }
        }
        .onAppear {
            controller.load(url: url)
        }
        .onDisappear {
            controller.stop()
        }
    }
}
