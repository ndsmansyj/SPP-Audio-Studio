import AVFoundation
import AppKit

// Run via scripts/test_interactions.sh, which creates an isolated home and silent audio fixtures.
@main
struct StudioInteractionTests {
    @MainActor static func main() throws {
        precondition(NSHomeDirectory().contains("studio-test."))
        precondition(StudioPage.allCases.map { $0.rawValue } == ["工作台", "格式转换", "人声分离", "声音克隆", "模型与环境", "达芬奇"])
        precondition(StudioPage.allCases.filter { $0.acceptsFiles } == [.workbench, .convert, .separate])
        precondition(StudioPage(url: URL(string: "spp-audio-studio://resolve")!) == .resolve)
        precondition(StudioPage(url: URL(string: "spp-audio-studio://other")!) == nil)
        print("PASS · Resolve is the sixth Studio page, supports menu routing and rejects workspace file drops")
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let gateState = AppState()
        let gateResolve = ResolveModel()
        func isBusy() -> Bool { StudioUpdates.hasWork(gateState, gateResolve) }
        precondition(!isBusy())
        gateState.tasks = [TaskItem(title: "test", mode: "test", status: "等待中", detail: "")]
        precondition(isBusy())
        gateState.tasks = []
        gateResolve.generating = "test"
        precondition(isBusy())
        gateResolve.generating = ""
        gateState.runtimeBusy = "mel"
        precondition(isBusy())
        gateState.runtimeBusy = nil
        precondition(!isBusy())
        print("PASS · restart waits for queued jobs, Resolve and component installs")
        let skill = home.appendingPathComponent("skill")
        let dest = home.appendingPathComponent("agent/skills/spp-audio-studio")
        let fm = FileManager.default
        try fm.createDirectory(at: skill, withIntermediateDirectories: true)
        try Data("test".utf8).write(to: skill.appendingPathComponent("SKILL.md"))
        for _ in 0..<2 {
            let message = try AgentSkill.install(source: skill, destination: dest)
            precondition(message.hasPrefix("已启用"))
        }
        let link = try fm.destinationOfSymbolicLink(atPath: dest.path)
        precondition(link == skill.path)
        try fm.removeItem(at: dest)
        try Data("custom".utf8).write(to: dest)
        _ = try AgentSkill.install(source: skill, destination: dest)
        let preserved = try String(contentsOf: dest, encoding: .utf8)
        precondition(preserved == "custom")
        print("PASS · Agent Skill install, repeat install and custom file protection")
        for (index, hz) in [60.0, 850.0, 9000.0].enumerated() {
            var meter = BandMeter(rate: 48000)
            let tone = (0..<4800).map { Float(0.32 * sin(2 * Double.pi * hz * Double($0) / 48000)) }
            let bands = tone.withUnsafeBufferPointer { meter.measure($0) }
            precondition([bands.low, bands.mid, bands.high][index] == bands.peak && bands.peak > 0.15)
        }
        let source = home.appendingPathComponent("interval-wave.cjs")
        let wave = WaveEngine(source: source)
        let bars = 31
        let start = wave.points(time: 0, bands: Bands(), bars: bars)
        let idle = wave.points(time: 0.1, bands: Bands(), bars: bars)
        precondition(start.count == 3 + 2 * bars && start[0] == 0 && idle[0] == 0)
        precondition(start[1] < idle[1] && start[2] == idle[2] && start[3] < idle[3])
        let peak = wave.points(time: 0.2, bands: Bands(low: 0.2), bars: bars)
        precondition(peak[0] > 0.75 && peak[2] > idle[2])
        var release = peak
        for tick in 3...25 {
            let next = wave.points(time: Double(tick) / 10, bands: Bands(), bars: bars)
            precondition(next[0] < release[0])
            release = next
        }
        precondition(release[0] < 0.001)
        print("PASS · three frequency bands, idle motion, attack and release")
        for (zone, bands) in [Bands(low: 0.2), Bands(mid: 0.2), Bands(high: 0.2)].enumerated() {
            let response = WaveEngine(source: source).points(time: 0, bands: bands, bars: bars)
            for offset in [3, 3 + bars] {
                let gains = (0..<bars).map { response[offset + $0] - start[offset + $0] }
                let strongest = gains.firstIndex(of: gains.max()!)!
                precondition(strongest / 10 == zone && gains[strongest] > 0.1)
            }
        }
        print("PASS · bass, mid and treble excite distinct fixed columns on both sides")
        var angle = release[1]
        for tick in 76...550 {
            let pulse = tick % 16 < 3
            let frame = wave.points(
                time: Double(tick) / 30, bands: Bands(low: pulse ? 0.3 : 0.015, mid: 0.08, high: 0.03), bars: bars)
            precondition(frame[1] > angle && frame[1] - angle < 0.03)
            angle = frame[1]
            precondition(frame[2] + 0.905 < 0.5 / 0.365)
            precondition(frame.dropFirst(3).allSatisfy { $0 > 0 && $0 <= 1 })
        }
        precondition(angle - release[1] > 2 * Double.pi)
        print("PASS · continuous orbit and bounded levels")
        var style = WaveStyle.record
        for expected in [WaveStyle.rings, .track, .record] {
            style = style.next
            precondition(style == expected && WaveStyle(rawValue: style.rawValue) == style)
        }
        // Mode changes must not reset the envelope or advance the clock twice.
        for tick in 551...750 {
            let time = Double(tick) / 30
            let bands = tick % 16 < 4 ? Bands(low: 0.3, mid: 0.12, high: 0.06) : Bands()
            let record = wave.points(time: time, bands: bands, bars: bars)
            let rings = wave.points(time: time, bands: bands, bars: bars, style: .rings)
            let track = wave.points(time: time, bands: bands, bars: bars, style: .track)
            precondition(record[0] == rings[0] && record[0] == track[0])
            precondition(rings.count == 124 && track.count == 99)
            precondition(rings.allSatisfy { $0.isFinite } && track.allSatisfy { $0.isFinite })
            for i in stride(from: 4, to: rings.count, by: 5) {
                let extent = max(rings[i + 1], rings[i + 2])
                precondition(extent < 74 && abs(rings[i]) + extent < 227)
                precondition((0...1).contains(rings[i + 4]))
            }
            precondition(track.dropFirst(3).allSatisfy { $0 > 0 && $0 <= 66 })
        }
        print("PASS · style cycle, continuous signal, ring and pointer bounds")
        let wav = home.appendingPathComponent("曲目 01.wav")
        let alt = home.appendingPathComponent("人声.wav")
        let ncm = home.appendingPathComponent("test.NCM")
        let scratch = ReferenceTake()
        try FileManager.default.copyItem(at: wav, to: scratch.scratch)
        let duration = try scratch.duration()
        precondition(abs(duration - 1) < 0.001)
        let saved = try scratch.keep()
        scratch.discard()
        let other = ReferenceTake()
        try FileManager.default.copyItem(at: alt, to: other.scratch)
        let savedAgain = try other.keep()
        precondition(saved != savedAgain && saved.path.hasPrefix(home.path))
        precondition(FileManager.default.contentsEqual(atPath: saved.path, andPath: wav.path))
        let cancelled = ReferenceTake()
        try FileManager.default.copyItem(at: wav, to: cancelled.scratch)
        cancelled.discard()
        precondition(!FileManager.default.fileExists(atPath: cancelled.scratch.path))
        precondition(FileManager.default.fileExists(atPath: saved.path))
        print("PASS · recording duration, unique takes, discard and source preservation")
        let draft = FileDraft(mode: .convertAndSeparate)
        draft.add([wav, ncm, wav, home, home.appendingPathComponent("missing.mp3")])
        precondition(draft.files == [wav, ncm])
        precondition(draft.message.contains("重复") && draft.message.contains("跳过 2"))
        draft.mode = .convert
        draft.submit { precondition($0 == [ncm]) }
        precondition(draft.files == [wav])
        draft.submit { _ in fatalError("重复提交或提交了不兼容文件") }
        draft.mode = .separate
        draft.add([alt])
        precondition(draft.compatible == [wav, alt])
        precondition(ToolMode.separate.accepts(ncm) && !ToolMode.convert.accepts(wav))
        precondition(AppState.friendlyErrorMessage("no such file or directory: shared").contains("找不到"))

        let errors = [
            ("Error opening input file: Permission denied", "权限"),
            ("NCM 格式转换失败：Error opening output file: No space left on device", "空间"),
            ("Audio: [Errno 2] No such file or directory: 'ffmpeg'", "FFmpeg"),
            ("ffmpeg: Error opening input file: No such file or directory", "找不到"),
            ("curl=60 SSL certificate problem", "证书"),
            ("curl=7, size=0", "网络"),
            ("curl=28, size=0", "超时"),
            ("Error opening output file: Read-only file system", "只读"),
            ("LibsndfileError: Format not recognised", "格式"),
            ("Error opening output file", "输出"),
            ("下载失败 curl=0, size=34, expected=100", "不完整")
        ]
        let mismatches = errors.filter { !AppState.friendlyErrorMessage($0.0).contains($0.1) }
        if !mismatches.isEmpty { print("FAIL", mismatches); exit(1) }
        print("PASS · specific errors take priority over wrapper messages")

        let log = DiagnosticLogger.shared
        let privateMessages = [
            "Error opening input file /Volumes/Secret Drive/Secret Edit/cue.wav: Permission denied",
            "OSError: '/Users/Secret Name/Project Secret/音频.wav'",
            "file:///Volumes/Secret%20Drive/Secret.wav",
            #"{"text":"Secret words","transcript":"Secret reference","project":"Secret job"}"#,
            "request --text 'Secret phrase' --ref-text Secret line",
            "https://host.invalid/path/Secret?token=Secret",
            "Authorization: Bearer Secret",
            "name=Secret@example.org",
            "FileNotFoundError: /private/var/folders/00/Secret/clip.wav",
            #"path=\/Volumes\/Secret Drive\/Secret Edit\/cue.wav"#,
            "旧版 ~/Library/Application Support/Secret/test.wav"
        ]
        let leaks = privateMessages.indices.filter { log.sanitize(privateMessages[$0]).contains("Secret") }
        if !leaks.isEmpty { print("FAIL · redaction", leaks); exit(1) }
        precondition(log.sanitize(privateMessages[0]).contains("Permission denied"))
        let ioMessage = "请在时间线上设置 I/O 范围"
        precondition(log.sanitize(ioMessage) == ioMessage)
        let legacy = log.directory.appendingPathComponent("install.log")
        try Data("[old] /Volumes/Secret Project/voice.wav: Permission denied\n".utf8).write(to: legacy)
        let safeReport = AppState().makeDiagnosticReport()
        precondition(!safeReport.contains("Secret") && safeReport.contains("Permission denied"))
        print("PASS · private paths, script fields, credentials and legacy log export")

        let setup = AppState()
        precondition(!setup.canInstallMissing && !setup.allComponentsReady)
        setup.checking = false
        setup.coreReady = true
        setup.modelsLoaded = true
        precondition(setup.missingComponents.count == 6 && setup.canInstallMissing)
        setup.qwenInstalled = true
        setup.qwenRuntimeInstalled = true
        setup.melInstalled = true
        setup.separatorInstalled = true
        setup.doctorOK = true
        setup.doctorChecks = ["asr_optional": false]
        precondition(setup.missingComponents.map { $0.1 } == ["asr", "whisper"])
        precondition(!setup.allComponentsReady && setup.canInstallMissing && setup.onlyWhisperMissing)
        setup.batchBusy = true
        precondition(!setup.canInstallMissing)
        setup.batchBusy = false
        setup.modelBusy = "mel"
        precondition(!setup.canInstallMissing)
        setup.modelBusy = nil
        setup.whisperInstalled = true
        setup.asrRuntimeInstalled = true
        precondition(!setup.allComponentsReady && !setup.canInstallMissing)
        setup.doctorChecks["asr_optional"] = true
        precondition(setup.allComponentsReady && !setup.canInstallMissing)
        setup.installAllComponents()
        precondition(!setup.batchBusy && setup.batchProgress.isEmpty)
        setup.doctorOK = false
        precondition(!setup.allComponentsReady && !setup.canInstallMissing)
        setup.qwenInstalled = false
        precondition(setup.missingComponents.count == 1 && setup.missingComponents[0] == ("model", "qwen"))
        setup.checking = true
        precondition(!setup.canInstallMissing)
        setup.checking = false
        setup.modelsLoaded = false
        precondition(!setup.canInstallMissing)
        setup.modelsLoaded = true
        setup.coreReady = false
        precondition(!setup.canInstallMissing)

        print("PASS · no install when ready, checking, unavailable or busy, only missing components offered")

        let state = AppState()
        let deadline = Date(timeIntervalSinceNow: 3)
        while state.tasks.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        precondition(state.tasks.count == 2)
        precondition(state.tasks[0].outputs.map(\.path) == [wav.path, alt.path])
        precondition(state.tasks[1].outputs.map(\.path) == [wav.path])
        state.togglePreview(wav.path)
        precondition(state.previewIsPlaying && state.previewPath == wav.path)
        state.togglePreview(wav.path)
        precondition(!state.previewIsPlaying)
        state.togglePreview(alt.path)
        precondition(state.previewIsPlaying && state.previewPath == alt.path)
        let stale = try AVAudioPlayer(contentsOf: wav)
        state.audioPlayerDidFinishPlaying(stale, successfully: true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        precondition(state.previewIsPlaying && state.previewPath == alt.path)
        state.stopPreview()
        precondition(!state.previewIsPlaying && state.previewPath == nil)
        state.clone(templateID: nil, temporaryRef: nil, text: "未选择声音")
        precondition(state.tasks.count == 2 && !state.voiceBusy)
        state.clone(templateID: "SecretTemplate", temporaryRef: nil, text: "一次")
        state.clone(templateID: "SecretTemplate", temporaryRef: nil, text: "一次")
        precondition(state.tasks.count == 3 && state.voiceBusy)
        print("PASS · file selection, compatibility, history, playback and submission guards")
        func waitFor(_ done: () -> Bool) {
            let end = Date(timeIntervalSinceNow: 5)
            while !done() && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        }
        waitFor { !state.voiceBusy }
        var failures = [String]()
        func expect(_ matches: Bool, _ label: String) {
            if !matches { failures.append(label) }
        }
        expect(state.tasks[0].rawError?.contains("No space left on device") == true, "specific raw error")
        expect(state.tasks[0].detail.contains("磁盘空间"), "task reason")
        expect(state.tasks[0].rawError?.contains("fixture stderr") == true, "worker stderr")
        expect(state.tasks[0].rawError?.contains("exit=4") == true, "worker exit")
        expect(!state.makeDiagnosticReport().contains("一次"), "script redaction")
        state.coreReady = true
        state.modelsLoaded = true
        state.installRuntime("asr")
        waitFor { state.runtimeBusy == nil && !state.checking }
        expect(state.modelStatusMessage.contains("权限"), "progress event followed by failure")
        expect(state.lastError.contains("exit=9"), "install exit")
        let resolve = ResolveModel()
        resolve.draft = "Secret input"
        resolve.send("refresh")
        waitFor { resolve.busy.isEmpty }
        expect(resolve.message.contains("权限"), "Resolve reason")
        expect(state.lastError.contains("refresh") && state.lastError.contains("exit=5"), "Resolve in latest error")
        let report = state.makeDiagnosticReport()
        expect(report.contains("[resolve.log]") && report.contains("Permission denied"), "Resolve in report")
        expect(!report.contains("Secret") && !report.contains("一次"), "report redaction")
        resolve.send("folder")
        waitFor { resolve.busy.isEmpty }
        expect(resolve.library?.uid == "isolated", "Resolve warnings separate from data")
        for file in ["app.log", "worker.log", "resolve.log"] {
            let text = (try? String(contentsOf: log.directory.appendingPathComponent(file), encoding: .utf8)) ?? ""
            expect(!text.isEmpty && !text.contains("Secret") && !text.contains("一次"), "safe " + file)
        }
        let blocked = log.directory.appendingPathComponent("blocked.log")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        log.append("blocked.log", "probe")
        waitFor { !state.diagnosticStatus.isEmpty }
        expect(state.diagnosticStatus.contains("日志写入失败"), "log write failure is visible")
        if !failures.isEmpty { print("FAIL", failures, state.tasks.first?.detail ?? "", state.modelStatusMessage, resolve.message); exit(1) }
        print("PASS · worker stderr and exit, incomplete installs, Resolve failures and privacy")
    }
}
