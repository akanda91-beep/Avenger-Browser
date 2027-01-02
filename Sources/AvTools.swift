import SwiftUI
import Speech
import AVFoundation
import WebKit

struct AvReaderSheet: View {
    let page: WKWebView
    @Environment(\.dismiss) private var dismiss
    @State private var article = ""
    @State private var size = 20.0
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(page.url?.host ?? "").font(.caption).foregroundStyle(.secondary)
                    Text(page.title ?? "").font(.largeTitle.bold())
                    Text(article).font(.system(size: CGFloat(size), design: .serif)).lineSpacing(7).textSelection(.enabled)
                }.padding(24)
            }.navigationTitle("Reader").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    ControlGroup {
                        Button("A−") { size = max(14,size-2) }
                        Button("A+") { size = min(34,size+2) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                let js = "Array.from((document.querySelector('article,main,[role=main]')||document.body).querySelectorAll('h2,h3,p,blockquote,li')).filter(n=>n.offsetHeight&&!n.closest('nav,aside,form,footer')).map(n=>n.innerText.trim()).filter(Boolean).join('\\n\\n').slice(0,250000)"
                page.evaluateJavaScript(js, in: nil, in: .defaultClient) { result in
                    let body = (try? result.get()) as? String ?? ""
                    article = body.isEmpty ? "No readable article found on this page." : body
                }
            }
        }
    }
}

@MainActor
final class AvDictation: ObservableObject {
    @Published var text = ""
    @Published var status = "Tap Record to dictate a search."
    @Published var running = false
    private let engine = AVAudioEngine()
    private var job: SFSpeechRecognitionTask?
    private var token = UUID()
    private var installed = false
    func stop() {
        token = UUID()
        engine.stop()
        if installed {
            engine.inputNode.removeTap(onBus: 0)
            installed = false
            try? AVAudioSession.sharedInstance().setCategory(.playback)
        }
        job?.cancel(); job = nil
        running = false
    }
    func start() {
        stop()
        let id = token
        running = true
        status = "Requesting permission…"
        SFSpeechRecognizer.requestAuthorization { response in
            DispatchQueue.main.async {
                guard self.token == id else { return }
                guard response == .authorized else { self.stop(); self.status = "Speech recognition permission required."; return }
                AVAudioSession.sharedInstance().requestRecordPermission { allowed in
                    DispatchQueue.main.async {
                        guard self.token == id else { return }
                        guard allowed else { self.stop(); self.status = "Microphone permission required."; return }
                        self.record(id)
                    }
                }
            }
        }
    }
    private func record(_ id: UUID) {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            stop(); status = "On-device dictation unavailable for this language."; return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, options: .defaultToSpeaker)
            try session.setActive(true)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.fileReadUnknown) }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
            installed = true
            try engine.start()
            status = "Listening…"
            job = recognizer.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self, self.token == id else { return }
                    if let result { self.text = result.bestTranscription.formattedString }
                    if result?.isFinal == true || error != nil { self.stop(); self.status = "Review your search or try again." }
                }
            }
        } catch { stop(); try? AVAudioSession.sharedInstance().setCategory(.playback); status = "Microphone unavailable." }
    }
}

struct AvVoiceSheet: View {
    let submit: (String) -> Void
    @StateObject private var voice = AvDictation()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform.circle.fill").font(.system(size: 58)).foregroundColor(.teal)
            Text(voice.status)
            TextField("Search", text: $voice.text).textFieldStyle(.roundedBorder)
            Button(voice.running ? "Stop" : "Record") { if voice.running { voice.stop() } else { voice.start() } }
            Button("Search") { voice.stop(); dismiss(); submit(voice.text) }.buttonStyle(.borderedProminent).disabled(voice.text.isEmpty)
        }.padding().presentationDetents([.medium]).onDisappear { voice.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in voice.stop() }
    }
}
