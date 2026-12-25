import AVFoundation
import Combine
import SwiftUI

// Only an accepted take enters the voice workflow. No microphone audio is ever
// mixed with the output tap, and recordings used by queued jobs stay immutable.
struct ReferenceTake {
    static let script = "今天的阳光很好，我推开窗，听见远处传来的音乐。我们慢慢走，去看看街角那家新开的唱片店。"
    static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24000.0, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
    ]
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("spp-take-\(UUID().uuidString).wav")
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/SPP Audio Studio/Recordings", isDirectory: true)
    }
    func discard() { try? FileManager.default.removeItem(at: scratch) }
    func keep() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(
            at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "录音-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(5)).wav"
        let url = Self.directory.appendingPathComponent(name)
        try fm.moveItem(at: scratch, to: url)
        return url
    }
    func duration() throws -> Double {
        let file = try AVAudioFile(forReading: scratch)
        return Double(file.length) / file.processingFormat.sampleRate
    }
}

@MainActor
final class ReferenceRecorder: ObservableObject {
    enum Stage { case ready, requesting, recording, review }
    @Published private(set) var stage: Stage = .ready
    @Published private(set) var seconds = 0.0
    @Published private(set) var meter = 0.0
    @Published private(set) var playing = false
    @Published private(set) var denied = false
    @Published private(set) var error = ""
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var take = ReferenceTake()
    private var requestID = UUID()
    static let limit = 30.0

    func start() {
        guard stage == .ready else { return }
        error = ""
        denied = false
        stage = .requesting
        let id = UUID()
        requestID = id
        Task { [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard let self, self.requestID == id, self.stage == .requesting else { return }
            guard granted else {
                self.denied = true
                self.error = "请在系统设置的「隐私与安全性 → 麦克风」中允许录音。"
                self.stage = .ready
                return
            }
            self.begin()
        }
    }
    private func begin() {
        do {
            let device = try AVAudioRecorder(url: take.scratch, settings: ReferenceTake.settings)
            device.isMeteringEnabled = true
            guard device.prepareToRecord(), device.record(forDuration: Self.limit) else {
                throw WorkerError.message("无法开始录音，请检查 Mac 的声音输入设备。")
            }
            recorder = device
            stage = .recording
        } catch {
            reset()
            self.error = error.localizedDescription
        }
    }
    func tick() {
        if let recorder {
            guard recorder.isRecording else {
                finish()
                return
            }
            seconds = recorder.currentTime
            recorder.updateMeters()
            meter = max(0, min(1, (Double(recorder.averagePower(forChannel: 0)) + 54) / 54))
        } else if let player, !player.isPlaying {
            stopPreview()
        }
    }
    func finish() {
        guard stage == .recording else { return }
        recorder?.stop()
        recorder = nil
        meter = 0
        do {
            seconds = try take.duration()
            guard seconds >= 1 else {
                reset()
                error = "录音太短，请重新录制，建议读 5–15 秒。"
                return
            }
            stage = .review
        } catch {
            reset()
            self.error = "录音未能写入，请检查输入设备和磁盘空间。"
        }
    }
    func togglePreview() {
        guard stage == .review else { return }
        if playing {
            stopPreview()
            return
        }
        do {
            let audio = try AVAudioPlayer(contentsOf: take.scratch)
            guard audio.play() else {
                error = "无法播放录音，请检查声音输出。"
                return
            }
            player = audio
            playing = true
        } catch { self.error = error.localizedDescription }
    }
    private func stopPreview() {
        player?.stop()
        player = nil
        playing = false
    }
    func accept() -> URL? {
        guard stage == .review else { return nil }
        stopPreview()
        do { return try take.keep() } catch {
            self.error = "保存失败，\(error.localizedDescription)"
            return nil
        }
    }
    func reset() {
        requestID = UUID()
        recorder?.stop()
        recorder = nil
        stopPreview()
        take.discard()
        take = ReferenceTake()
        seconds = 0
        meter = 0
        error = ""
        stage = .ready
    }
}

struct RecordReferenceButton: View {
    @EnvironmentObject var state: AppState
    @State private var showing = false
    let use: (URL, String) -> Void
    var body: some View {
        Button {
            state.stopPreview()
            showing = true
        } label: {
            Label("录音", systemImage: "mic.fill")
        }
        .sheet(isPresented: $showing) { ReferenceRecordingSheet(use: use) }
    }
}

struct ReferenceRecordingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var input = ReferenceRecorder()
    @State private var transcript = ReferenceTake.script
    let use: (URL, String) -> Void
    private let clock = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("录制参考音").font(.title2.weight(.medium))
                Spacer()
                Circle().fill(input.stage == .recording ? AppUI.signal : AppUI.line).frame(width: 9, height: 9)
                Text(String(format: "%04.1f / 30 s", input.seconds)).font(.system(.body, design: .monospaced))
            }
            HStack(spacing: 3) {
                ForEach(0..<48, id: \.self) { i in
                    Rectangle().fill(Double(i) < input.meter * 48 ? AppUI.signal : AppUI.line)
                }
            }.frame(height: 13).accessibilityLabel("麦克风电平")
            HStack {
                Text("朗读原文").font(AppUI.sectionTitle)
                Spacer()
                Button(transcript.isEmpty ? "填入示例" : "清空") {
                    transcript = transcript.isEmpty ? ReferenceTake.script : ""
                }
                .buttonStyle(StudioButton(kind: .quiet, height: 24)).disabled(input.stage == .recording)
            }
            TextField("可以自由说话，录完后填写实际说的内容", text: $transcript, axis: .vertical)
                .font(.system(size: 18)).lineSpacing(5).lineLimit(3...5).textFieldStyle(.plain).padding(12)
                .background(Color.white.opacity(0.55)).overlay(Rectangle().strokeBorder(AppUI.line))
                .disabled(input.stage == .recording)
            Text(input.stage == .review ? "请核对原文与录音一致。使用后会在本机保留 WAV 文件。" : "用 Mac 当前输入设备录音。照着读或换成自己的话，建议 5–15 秒。")
                .font(AppUI.caption).foregroundStyle(AppUI.dim)
            if !input.error.isEmpty {
                Text(input.error).font(AppUI.caption).foregroundStyle(AppUI.tone)
                if input.denied {
                    Button("打开麦克风设置") {
                        if let url = URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
                        {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button("取消") {
                    input.reset()
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Spacer()
                switch input.stage {
                case .ready:
                    Button {
                        input.start()
                    } label: {
                        Label("开始录音", systemImage: "mic.fill")
                    }.buttonStyle(StudioButton(kind: .primary, height: 36))
                case .requesting: Text("等待麦克风授权…")
                case .recording:
                    Button {
                        input.finish()
                    } label: {
                        Label("停止录音", systemImage: "stop.fill")
                    }.buttonStyle(StudioButton(kind: .dark, height: 36))
                case .review:
                    Button("重录") { input.reset() }
                    Button(input.playing ? "停止试听" : "试听") { input.togglePreview() }
                    Button("使用录音") {
                        if let url = input.accept() {
                            use(url, transcript.trimmingCharacters(in: .whitespacesAndNewlines))
                            dismiss()
                        }
                    }.buttonStyle(StudioButton(kind: .primary, height: 36))
                }
            }
        }.padding(26).frame(width: 540).background(AppUI.paper).foregroundStyle(AppUI.ink)
            .buttonStyle(StudioButton()).interactiveDismissDisabled(input.stage != .ready)
            .onReceive(clock) { _ in input.tick() }.onDisappear { input.reset() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                input.reset()
            }
    }
}
