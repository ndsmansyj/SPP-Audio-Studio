import SwiftUI
import Foundation
import AppKit
import AVFoundation
import UniformTypeIdentifiers

enum SidebarItem: String, CaseIterable, Identifiable {
    case workbench = "工作台"
    case convert = "格式转换"
    case separate = "人声分离"
    case clone = "声音克隆"
    case environment = "模型与环境"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .workbench: return "square.grid.2x2"
        case .convert: return "arrow.triangle.2.circlepath"
        case .separate: return "waveform.path.ecg"
        case .clone: return "waveform.badge.plus"
        case .environment: return "cpu"
        }
    }
}

enum ToolMode: String, CaseIterable, Identifiable {
    case convert = "转换"
    case separate = "分离"
    case convertAndSeparate = "转换 + 分离"
    var id: String { rawValue }
}

struct TaskItem: Identifiable {
    let id = UUID()
    let title: String
    let mode: String
    var status: String
    var detail: String
    var rawError: String? = nil
    var outputPath: String?
}
struct VoiceTemplate: Identifiable, Hashable {
    let id: String
    let name: String
    let referenceText: String
    let note: String
    let isDefault: Bool
    let isBundled: Bool
    let referenceAudioPath: String?
}

enum WorkerError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let value): return value }
    }
}


final class DiagnosticLogger {
    static let shared = DiagnosticLogger()

    let directory: URL
    private let maxBytes = 2 * 1024 * 1024
    private let generations = 5
    private let queue = DispatchQueue(label: "com.spp.audio-studio.logger")

    private init() {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/SPP Audio Studio", isDirectory: true)
        directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    func sanitize(_ text: String) -> String {
        var value = text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        if let regex = try? NSRegularExpression(pattern: #"/Users/[^/\s]+"#) {
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            value = regex.stringByReplacingMatches(in: value, range: range, withTemplate: "~")
        }
        if let regex = try? NSRegularExpression(pattern: #"~/[^\s\"']+"#) {
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            value = regex.stringByReplacingMatches(in: value, range: range, withTemplate: "~/<redacted>")
        }
        return value
    }

    func append(_ file: String, _ message: String) {
        queue.async {
            let url = self.directory.appendingPathComponent(file)
            self.rotateIfNeeded(url)
            let formatter = ISO8601DateFormatter()
            let line = "[\(formatter.string(from: Date()))] \(self.sanitize(message))\n"
            guard let data = line.data(using: .utf8) else { return }
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: data)
                return
            }
            do {
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.close()
            } catch {}
        }
    }

    func tail(_ file: String, lines: Int = 20) -> [String] {
        let url = directory.appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data.suffix(64 * 1024), encoding: .utf8) else { return [] }
        return Array(text.split(separator: "\n").suffix(lines)).map(String.init)
    }

    private func rotateIfNeeded(_ url: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.intValue >= maxBytes else { return }
        for index in stride(from: generations - 1, through: 1, by: -1) {
            let src = URL(fileURLWithPath: url.path + ".\(index)")
            let dst = URL(fileURLWithPath: url.path + ".\(index + 1)")
            if FileManager.default.fileExists(atPath: src.path) {
                try? FileManager.default.removeItem(at: dst)
                try? FileManager.default.moveItem(at: src, to: dst)
            }
        }
        let first = URL(fileURLWithPath: url.path + ".1")
        try? FileManager.default.removeItem(at: first)
        try? FileManager.default.moveItem(at: url, to: first)
    }
}

final class AppState: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var tasks: [TaskItem] = []
    @Published var doctorChecks: [String: Bool] = [:]
    @Published var coreReady = false
    @Published var doctorOK = false
    @Published var voices: [VoiceTemplate] = []
    @Published var voiceBusy = false
    @Published var voiceStatus = ""
    @Published var lastVoiceOutput: String?

    @Published var downloadSource = "auto"
    @Published var whisperInstalled = false
    @Published var whisperModelSource = "missing"
    @Published var whisperModelPath = ""
    @Published var asrRuntimeInstalled = false
    @Published var asrRuntimeSource = "missing"
    @Published var qwenInstalled = false
    @Published var qwenModelSource = "missing"
    @Published var qwenModelPath = ""
    @Published var melInstalled = false
    @Published var melModelSource = "missing"
    @Published var melModelPath = ""
    @Published var qwenRuntimeInstalled = false
    @Published var qwenRuntimeSource = "missing"
    @Published var separatorInstalled = false
    @Published var separatorSource = "missing"
    @Published var batchBusy = false
    @Published var batchProgress = ""
    @Published var modelBusy: String?
    @Published var runtimeBusy: String?
    @Published var modelStatusMessage = ""

    @Published var previewPath: String?
    @Published var previewIsPlaying = false
    @Published var previewStatus = ""

    @Published var lastError = ""
    @Published var lastTaskSummary = "尚无任务"
    @Published var diagnosticStatus = ""

    private var previewPlayer: AVAudioPlayer?
    private let logger = DiagnosticLogger.shared
    private let taskExecutionQueue = DispatchQueue(label: "com.spp.audio-studio.task-execution", qos: .userInitiated)

    override init() {
        super.init()
        logger.append("app.log", "app launch version=\(appVersion)")
        loadPersistedHistory()
    }

    private var historyURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SPP Audio Studio/history.jsonl")
    }

    private func loadPersistedHistory() {
        let url = historyURL
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8) else { return }
            let fm = FileManager.default
            let loaded: [TaskItem] = text.split(separator: "\n").suffix(200).reversed().compactMap { row in
                guard let rowData = String(row).data(using: .utf8),
                      let item = try? JSONSerialization.jsonObject(with: rowData) as? [String: Any] else { return nil }
                let kind = item["kind"] as? String ?? ""
                let mode = kind == "convert" ? "转换" : (kind == "separate" ? "分离" : "声音克隆")
                let failed = (item["status"] as? String) == "failed"
                let source = item["source"] as? String ?? ""
                let output = item["output"] as? String ?? ""
                var title = kind == "clone" ? "声音克隆" : URL(fileURLWithPath: source).lastPathComponent
                if title.isEmpty { title = mode }
                var outputPath: String?
                if !output.isEmpty {
                    var isDirectory: ObjCBool = false
                    if fm.fileExists(atPath: output, isDirectory: &isDirectory), !isDirectory.boolValue {
                        outputPath = output
                        if kind == "clone" { title = URL(fileURLWithPath: output).lastPathComponent }
                    }
                }
                var detail = item["detail"] as? String ?? ""
                if detail.isEmpty { detail = failed ? "历史任务失败" : "历史记录" }
                if let time = item["time"] as? String, !time.isEmpty {
                    detail += " · " + time.replacingOccurrences(of: "T", with: " ")
                }
                return TaskItem(title: title, mode: mode, status: failed ? "失败" : "完成", detail: detail, outputPath: outputPath)
            }
            guard !loaded.isEmpty else { return }
            DispatchQueue.main.async { self.tasks.append(contentsOf: loaded) }
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    private var workerURL: URL? {
        Bundle.main.url(forResource: "spp_worker", withExtension: "py", subdirectory: "worker")
    }

    private var bundledFormatConverter: URL? {
        Bundle.main.url(forResource: "format_converter", withExtension: nil, subdirectory: "bin")
    }

    private var bundledDefaultVoice: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("default_voice", isDirectory: true)
    }

    private var bundledPythonCore: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("runtime/python/bin/python3.11")
    }

    private func workerEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "PYTHONPATH")
        env.removeValue(forKey: "PYTHONHOME")
        env["PYTHONNOUSERSITE"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        if let converter = bundledFormatConverter { env["SPP_FORMAT_BIN"] = converter.path }
        if let voice = bundledDefaultVoice { env["SPP_DEFAULT_VOICE_DIR"] = voice.path }
        if let python = bundledPythonCore {
            env["SPP_PYTHON_CORE"] = python.path
            env["PATH"] = python.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        }
        return env
    }
    static func friendlyErrorMessage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "处理失败，请重试" }
        let lower = trimmed.lowercased()

        if lower.contains("format not recognised") || lower.contains("libsndfileerror") || lower.contains("error opening") {
            return "不支持该音频格式或文件已损坏，请确认文件完整或先转为 WAV / MP3 / FLAC"
        }
        if trimmed.contains("NCM") && (trimmed.contains("转换失败") || trimmed.contains("格式转换器")) {
            return "NCM 格式转换失败，请确认文件未损坏且内置转换器完整"
        }
        if trimmed.contains("音频解码失败") || trimmed.contains("M4A/AAC 解码失败") || lower.contains("invalid data found") {
            return "音频解码失败，文件可能已损坏或编码不受支持"
        }
        if lower.contains("no space left on device") || lower.contains("enospc") {
            return "磁盘空间不足，请清理存储空间后重试"
        }
        if lower.contains("permission denied") || lower.contains("operation not permitted") {
            return "没有权限访问该文件或输出目录，请检查系统读写权限"
        }
        if lower.contains("out of memory") || lower.contains("cannot allocate memory") || (lower.contains("mps") && lower.contains("memory")) {
            return "内存不足，请关闭其他占用较大的程序或缩短音频后重试"
        }
        if trimmed.contains("超时") || lower.contains("timed out") || lower.contains("curl=28") {
            return "网络或处理超时，请检查网络连接或稍后重试"
        }
        if lower.contains("curl=6") || lower.contains("curl=7") || lower.contains("could not resolve host") || lower.contains("failed to connect") || lower.contains("connection reset") {
            return "网络连接失败，请检查网络或在“模型与环境”中切换下载源"
        }
        if lower.contains("checksum=") || lower.contains("checksum_mismatch") || lower.contains("sha") {
            return "模型文件校验未通过（下载不完整），请重新点击下载"
        }
        if lower.contains("no such file or directory") || trimmed.contains("文件不存在") {
            return "找不到指定文件，文件可能已被移动或删除"
        }
        if lower.contains("ffmpeg") && (lower.contains("not found") || lower.contains("missing") || trimmed.contains("缺少") || trimmed.contains("不可用")) {
            return "缺少 FFmpeg 解码组件，请在“模型与环境”中修复运行环境"
        }
        if trimmed.contains("Traceback (most recent call last)") || (trimmed.contains("\n") && trimmed.count > 100) {
            return "处理失败，点击右侧复制按钮可复制完整报错详情"
        }
        return trimmed
    }

    private func recordError(_ message: String, context: String) {
        let safe = logger.sanitize(message)
        logger.append("app.log", "error context=\(context) message=\(safe)")
        DispatchQueue.main.async {
            self.lastError = safe
        }
    }

    private func runWorkerSync(_ arguments: [String]) throws -> [String: Any] {
        let command = arguments.first ?? "unknown"
        let logFile = (command.contains("download") || command.contains("runtime-install")) ? "install.log" : "worker.log"

        guard let worker = workerURL else {
            let message = "App 内缺少统一 Worker"
            recordError(message, context: command)
            throw WorkerError.message(message)
        }
        guard let python = bundledPythonCore,
              FileManager.default.isExecutableFile(atPath: python.path) else {
            let message = "App 内缺少 Python Core"
            recordError(message, context: command)
            throw WorkerError.message(message)
        }

        logger.append(logFile, "worker start command=\(command)")

        let process = Process()
        process.executableURL = python
        process.arguments = [worker.path] + arguments
        process.environment = workerEnvironment()

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
        } catch {
            let message = "Worker 启动失败：\(error.localizedDescription)"
            recordError(message, context: command)
            logger.append(logFile, message)
            throw WorkerError.message(message)
        }

        var outData = Data()
        var errData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = stdout.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = stderr.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        process.waitUntilExit()
        readGroup.wait()

        let outText = String(data: outData, encoding: .utf8) ?? ""
        let errText = String(data: errData, encoding: .utf8) ?? ""
        let jsonLine = outText.split(separator: "\n").map(String.init).last { $0.hasPrefix("{") }

        if let line = jsonLine,
           let data = line.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if (json["ok"] as? Bool) == false {
                let message = (json["error"] as? String) ?? "任务失败"
                recordError(message, context: command)
                logger.append(logFile, "worker failed command=\(command) exit=\(process.terminationStatus) message=\(message)")
                throw WorkerError.message(message)
            }
            logger.append(logFile, "worker done command=\(command) exit=\(process.terminationStatus)")
            return json
        }

        let combined = (errText + "\n" + outText).trimmingCharacters(in: .whitespacesAndNewlines)
        let message = combined.isEmpty ? "Worker 返回异常（exit \(process.terminationStatus)）" : combined
        recordError(message, context: command)
        logger.append(logFile, "worker parse failure command=\(command) exit=\(process.terminationStatus) message=\(message)")
        throw WorkerError.message(message)
    }

    private func mutateTask(_ id: UUID, status: String, detail: String, rawError: String? = nil, output: String? = nil) {
        DispatchQueue.main.async {
            guard let index = self.tasks.firstIndex(where: { $0.id == id }) else { return }
            self.tasks[index].status = status
            self.tasks[index].detail = detail
            if let rawError { self.tasks[index].rawError = rawError }
            if let output { self.tasks[index].outputPath = output }
        }
    }
    func process(
        _ urls: [URL],
        mode: ToolMode,
        outputMode: String = "beside",
        customOutputDir: String = "",
        keep: String = "instrumental"
    ) {
        guard !urls.isEmpty else { return }
        let items: [(URL, UUID)] = urls.map { url in
            let item = TaskItem(title: url.lastPathComponent, mode: mode.rawValue, status: "等待中", detail: "", outputPath: nil)
            tasks.insert(item, at: 0)
            return (url, item.id)
        }
        taskExecutionQueue.async {
            for (url, id) in items {
                let summary = "\(mode.rawValue) · .\(url.pathExtension.lowercased())"
                DispatchQueue.main.async { self.lastTaskSummary = summary + " · 处理中" }
                self.logger.append("app.log", "task start mode=\(mode.rawValue) ext=.\(url.pathExtension.lowercased())")
                self.mutateTask(id, status: "处理中", detail: "正在执行…")
                do {
                    let output = try self.processOne(
                        url,
                        mode: mode,
                        outputMode: outputMode,
                        customOutputDir: customOutputDir,
                        keep: keep
                    )
                    DispatchQueue.main.async { self.lastTaskSummary = summary + " · 完成" }
                    self.logger.append("app.log", "task done mode=\(mode.rawValue) ext=.\(url.pathExtension.lowercased())")
                    self.mutateTask(id, status: "完成", detail: "已完成", output: output)
                } catch {
                    let raw = self.logger.sanitize(error.localizedDescription)
                    let friendly = AppState.friendlyErrorMessage(raw)
                    DispatchQueue.main.async { self.lastTaskSummary = summary + " · 失败" }
                    self.recordError(raw, context: "task \(mode.rawValue)")
                    self.mutateTask(id, status: "失败", detail: friendly, rawError: raw)
                }
            }
        }
    }

    private func effectiveOutputDir(for source: URL, outputMode: String, customOutputDir: String) -> String {
        if outputMode == "custom" && !customOutputDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return NSString(string: customOutputDir).expandingTildeInPath
        }
        return source.deletingLastPathComponent().path
    }

    private func processOne(
        _ url: URL,
        mode: ToolMode,
        outputMode: String,
        customOutputDir: String,
        keep: String
    ) throws -> String? {
        let targetDir = effectiveOutputDir(for: url, outputMode: outputMode, customOutputDir: customOutputDir)

        switch mode {
        case .convert:
            guard url.pathExtension.lowercased() == "ncm" else {
                throw WorkerError.message("转换模式当前用于受支持的特殊格式")
            }
            let json = try runWorkerSync(["convert", url.path, "--output-dir", targetDir])
            return json["output"] as? String

        case .separate:
            let json = try runWorkerSync([
                "separate", url.path,
                "--output-dir", targetDir,
                "--keep", keep
            ])
            return (json["instrumental"] as? String) ?? (json["vocals"] as? String)

        case .convertAndSeparate:
            if url.pathExtension.lowercased() == "ncm" {
                let converted = try runWorkerSync(["convert", url.path, "--output-dir", targetDir])
                guard let audio = converted["output"] as? String else {
                    throw WorkerError.message("转换完成但没有拿到输出路径")
                }
                let separated = try runWorkerSync([
                    "separate", audio,
                    "--output-dir", targetDir,
                    "--keep", keep
                ])
                return (separated["instrumental"] as? String) ?? (separated["vocals"] as? String) ?? audio
            } else {
                let separated = try runWorkerSync([
                    "separate", url.path,
                    "--output-dir", targetDir,
                    "--keep", keep
                ])
                return (separated["instrumental"] as? String) ?? (separated["vocals"] as? String) ?? url.path
            }
        }
    }
    func refreshDoctor() {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let json = try self.runWorkerSync(["doctor"])
                let checks = json["checks"] as? [String: Bool] ?? [:]
                DispatchQueue.main.async {
                    self.doctorChecks = checks
                    self.coreReady = json["core_ready"] as? Bool ?? false
                    self.doctorOK = json["ready"] as? Bool ?? false
                }
            } catch {
                DispatchQueue.main.async {
                    self.coreReady = false
                    self.doctorOK = false
                    self.doctorChecks = ["worker": false]
                }
            }
        }
    }

    func refreshModels() {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let json = try self.runWorkerSync(["model-status"])
                let models = json["models"] as? [String: Any] ?? [:]
                let runtime = json["runtime"] as? [String: Any] ?? [:]
                let whisper = models["whisper"] as? [String: Any] ?? [:]
                let asr = runtime["asr_python"] as? [String: Any] ?? [:]
                let qwen = models["qwen"] as? [String: Any] ?? [:]
                let mel = models["mel_deux"] as? [String: Any] ?? [:]
                let qrun = runtime["qwen_python"] as? [String: Any] ?? [:]
                let sep = runtime["separator"] as? [String: Any] ?? [:]
                DispatchQueue.main.async {
                    self.downloadSource = json["download_source"] as? String ?? "auto"
                    self.whisperInstalled = whisper["installed"] as? Bool ?? false
                    self.whisperModelSource = whisper["source"] as? String ?? "missing"
                    self.whisperModelPath = whisper["path"] as? String ?? ""
                    self.asrRuntimeInstalled = asr["installed"] as? Bool ?? false
                    self.asrRuntimeSource = asr["source"] as? String ?? "missing"
                    self.qwenInstalled = qwen["installed"] as? Bool ?? false
                    self.qwenModelSource = qwen["source"] as? String ?? "missing"
                    self.qwenModelPath = qwen["path"] as? String ?? ""
                    self.melInstalled = mel["installed"] as? Bool ?? false
                    self.melModelSource = mel["source"] as? String ?? "missing"
                    self.melModelPath = mel["path"] as? String ?? ""
                    self.qwenRuntimeInstalled = qrun["installed"] as? Bool ?? false
                    self.qwenRuntimeSource = qrun["source"] as? String ?? "missing"
                    self.separatorInstalled = sep["installed"] as? Bool ?? false
                    self.separatorSource = sep["source"] as? String ?? "missing"
                }
            } catch {
                DispatchQueue.main.async {
                    self.modelStatusMessage = error.localizedDescription
                }
            }
        }
    }

    func setDownloadSource(_ source: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try self.runWorkerSync(["download-source", source])
                DispatchQueue.main.async { self.downloadSource = source }
            } catch {
                DispatchQueue.main.async { self.modelStatusMessage = error.localizedDescription }
            }
        }
    }

    func linkModel(kind: String, url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let flag = kind == "qwen" ? "--qwen-model-dir" : (kind == "whisper" ? "--asr-model" : "--mel-model-dir")
                _ = try self.runWorkerSync(["model-link", flag, url.path])
                DispatchQueue.main.async { self.modelStatusMessage = "已链接本地模型" }
                self.refreshModels()
                self.refreshDoctor()
            } catch {
                DispatchQueue.main.async { self.modelStatusMessage = error.localizedDescription }
            }
        }
    }

    func downloadModel(_ kind: String) {
        guard modelBusy == nil else { return }
        modelBusy = kind
        modelStatusMessage = kind == "qwen" ? "正在下载并校验 Qwen3-TTS…" : (kind == "whisper" ? "正在下载并校验 Whisper…" : "正在下载并校验 Mel-Deux…")
        let source = downloadSource
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let command = ["model-download", kind, "--source", source]
                _ = try self.runWorkerSync(command)
                DispatchQueue.main.async {
                    self.modelBusy = nil
                    self.modelStatusMessage = "模型下载与校验完成"
                }
                self.refreshModels()
                self.refreshDoctor()
            } catch {
                DispatchQueue.main.async {
                    self.modelBusy = nil
                    self.modelStatusMessage = error.localizedDescription
                }
            }
        }
    }

    func installRuntime(_ kind: String) {
        guard runtimeBusy == nil else { return }
        runtimeBusy = kind
        let label = kind == "qwen" ? "Qwen / MLX" : (kind == "asr" ? "Whisper ASR" : "Mel Separator")
        modelStatusMessage = "正在安装 \(label) 运行环境…"
        logger.append("install.log", "runtime install requested kind=\(kind)")
        let source = downloadSource
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try self.runWorkerSync(["runtime-install", kind, "--source", source])
                DispatchQueue.main.async {
                    self.runtimeBusy = nil
                    self.modelStatusMessage = "\(label) 运行环境安装完成"
                }
                self.logger.append("install.log", "runtime install completed kind=\(kind)")
                self.refreshModels()
                self.refreshDoctor()
            } catch {
                let message = self.logger.sanitize(error.localizedDescription)
                DispatchQueue.main.async {
                    self.runtimeBusy = nil
                    self.modelStatusMessage = message
                }
                self.recordError(message, context: "runtime-install \(kind)")
            }
        }
    }

    func installAllComponents() {
        guard !batchBusy && modelBusy == nil && runtimeBusy == nil else { return }
        let work: [(String, String)] = [
            ("runtime", "qwen"), ("model", "qwen"),
            ("runtime", "mel"), ("model", "mel"),
            ("runtime", "asr"), ("model", "whisper")
        ].filter { type, kind in
            switch (type, kind) {
            case ("runtime", "qwen"): return !qwenRuntimeInstalled
            case ("model", "qwen"): return !qwenInstalled
            case ("runtime", "mel"): return !separatorInstalled
            case ("model", "mel"): return !melInstalled
            case ("runtime", "asr"): return !asrRuntimeInstalled
            case ("model", "whisper"): return !whisperInstalled
            default: return false
            }
        }
        guard !work.isEmpty else {
            batchProgress = "所需组件已经安装"
            return
        }
        batchBusy = true
        let source = downloadSource
        DispatchQueue.global(qos: .userInitiated).async {
            for (index, item) in work.enumerated() {
                let (type, kind) = item
                let label = kind == "qwen" ? "Qwen" : (kind == "mel" ? "Mel" : "Whisper")
                DispatchQueue.main.async {
                    self.batchProgress = "第 \(index + 1)/\(work.count) 项：\(type == "runtime" ? "安装" : "下载") \(label)…"
                }
                do {
                    let command = type == "runtime" ? "runtime-install" : "model-download"
                    let arguments: [String]
                    arguments = [command, kind, "--source", source]
                    _ = try self.runWorkerSync(arguments)
                } catch {
                    let message = self.logger.sanitize(error.localizedDescription)
                    DispatchQueue.main.async {
                        self.batchBusy = false
                        self.batchProgress = "\(label) 失败：\(message)"
                    }
                    self.recordError(message, context: "install-all \(kind)")
                    self.refreshModels()
                    self.refreshDoctor()
                    return
                }
            }
            DispatchQueue.main.async {
                self.batchBusy = false
                self.batchProgress = "模型与运行环境安装完成"
            }
            self.refreshModels()
            self.refreshDoctor()
        }
    }

    func seedDefaultVoice() {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try self.runWorkerSync(["seed-default-voice"])
                self.refreshVoices()
            } catch {
                DispatchQueue.main.async { self.voiceStatus = error.localizedDescription }
            }
        }
    }

    func refreshVoices() {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let json = try self.runWorkerSync(["voice-list"])
                let rows = json["templates"] as? [[String: Any]] ?? []
                let values = rows.map { row -> VoiceTemplate in
                    // voice-list exposes the folder and reference_audio filename.
                    // Keep it separate from the display name: the bundled/default
                    // voice is copied to the same managed Voices folder as user voices.
                    let referencePath: String? = {
                        guard let folder = row["folder"] as? String, !folder.isEmpty,
                              let filename = row["reference_audio"] as? String, !filename.isEmpty,
                              (filename as NSString).lastPathComponent == filename else { return nil }
                        return URL(fileURLWithPath: folder, isDirectory: true)
                            .appendingPathComponent(filename).path
                    }()
                    return VoiceTemplate(
                        id: row["id"] as? String ?? UUID().uuidString,
                        name: row["name"] as? String ?? "未命名",
                        referenceText: row["reference_text"] as? String ?? "",
                        note: row["note"] as? String ?? "",
                        isDefault: row["default"] as? Bool ?? false,
                        isBundled: row["bundled"] as? Bool ?? false,
                        referenceAudioPath: referencePath
                    )
                }
                DispatchQueue.main.async { self.voices = values }
            } catch {
                DispatchQueue.main.async { self.voiceStatus = error.localizedDescription }
            }
        }
    }
    func saveVoice(name: String, ref: URL, refText: String, note: String, makeDefault: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            var args = ["voice-save", "--name", name, "--ref-audio", ref.path]
            if !refText.isEmpty { args += ["--ref-text", refText] }
            if !note.isEmpty { args += ["--note", note] }
            if makeDefault { args.append("--default") }
            do {
                _ = try self.runWorkerSync(args)
                DispatchQueue.main.async { self.voiceStatus = "人声模板已保存" }
                self.refreshVoices()
            } catch {
                DispatchQueue.main.async { self.voiceStatus = error.localizedDescription }
            }
        }
    }

    func setDefaultVoice(_ id: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try self.runWorkerSync(["voice-default", id])
                self.refreshVoices()
            } catch {
                DispatchQueue.main.async { self.voiceStatus = error.localizedDescription }
            }
        }
    }

    func deleteVoice(_ id: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try self.runWorkerSync(["voice-delete", id])
                DispatchQueue.main.async { self.voiceStatus = "人声模板已删除" }
                self.refreshVoices()
            } catch {
                DispatchQueue.main.async { self.voiceStatus = error.localizedDescription }
            }
        }
    }

    func clone(templateID: String?, temporaryRef: URL?, temporaryRefText: String = "", text: String, outputDir: String = "") {
        let script = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty else {
            voiceStatus = "先输入需要生成的文案"
            return
        }

        let title = String(script.prefix(18))
        let item = TaskItem(
            title: title.isEmpty ? "声音克隆" : title,
            mode: "声音克隆",
            status: "等待中",
            detail: "已加入生成队列",
            outputPath: nil
        )
        tasks.insert(item, at: 0)
        voiceStatus = "已加入生成队列"
        let taskID = item.id
        let expandedOutput = NSString(string: outputDir).expandingTildeInPath

        taskExecutionQueue.async {
            self.mutateTask(taskID, status: "处理中", detail: "正在生成…")
            DispatchQueue.main.async {
                self.voiceBusy = true
                self.voiceStatus = "正在生成…"
            }
            do {
                let json: [String: Any]
                if let ref = temporaryRef {
                    var args = ["clone", "--ref-audio", ref.path, "--text", script]
                    let referenceText = temporaryRefText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !referenceText.isEmpty { args += ["--ref-text", referenceText] }
                    if !expandedOutput.isEmpty { args += ["--output-dir", expandedOutput] }
                    json = try self.runWorkerSync(args)
                } else if let id = templateID {
                    var args = ["voice-clone", id, "--text", script]
                    if !expandedOutput.isEmpty { args += ["--output-dir", expandedOutput] }
                    json = try self.runWorkerSync(args)
                } else if let first = self.voices.first(where: { $0.isDefault }) ?? self.voices.first {
                    var args = ["voice-clone", first.id, "--text", script]
                    if !expandedOutput.isEmpty { args += ["--output-dir", expandedOutput] }
                    json = try self.runWorkerSync(args)
                } else {
                    throw WorkerError.message("先建立一个人声模板，或选择临时参考音")
                }

                let output = json["path"] as? String
                self.mutateTask(taskID, status: "完成", detail: "生成完成", output: output)
                DispatchQueue.main.async {
                    self.voiceBusy = false
                    self.voiceStatus = "生成完成"
                    self.lastVoiceOutput = output
                }
            } catch {
                let raw = self.logger.sanitize(error.localizedDescription)
                let friendly = AppState.friendlyErrorMessage(raw)
                self.recordError(raw, context: "task 声音克隆")
                self.mutateTask(taskID, status: "失败", detail: friendly, rawError: raw)
                DispatchQueue.main.async {
                    self.voiceBusy = false
                    self.voiceStatus = friendly
                }
            }
        }
    }

    func togglePreview(_ path: String?) {
        guard let path, FileManager.default.fileExists(atPath: path) else {
            previewStatus = "试听文件不存在"
            return
        }

        if previewPath == path, let player = previewPlayer {
            if player.isPlaying {
                player.pause()
                previewIsPlaying = false
                previewStatus = "已暂停"
            } else {
                previewIsPlaying = player.play()
                previewStatus = previewIsPlaying ? "正在试听" : "试听失败：无法继续播放音频"
            }
            return
        }

        previewPlayer?.stop()
        do {
            let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
            player.delegate = self
            player.prepareToPlay()
            guard player.play() else {
                throw WorkerError.message("无法播放这个音频文件")
            }
            previewPlayer = player
            previewPath = path
            previewIsPlaying = true
            previewStatus = "正在试听"
        } catch {
            previewPlayer = nil
            previewPath = nil
            previewIsPlaying = false
            previewStatus = "试听失败：" + error.localizedDescription
        }
    }

    func stopPreview() {
        previewPlayer?.stop()
        previewPlayer = nil
        previewPath = nil
        previewIsPlaying = false
        previewStatus = ""
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            self.previewIsPlaying = false
            self.previewStatus = flag ? "试听完成" : "试听中断"
        }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var architectureName: String {
        #if arch(arm64)
        return "arm64 / Apple Silicon"
        #else
        return "unknown"
        #endif
    }

    func makeDiagnosticReport() -> String {
        let pythonOK = bundledPythonCore.map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? false
        let recent = (
            logger.tail("app.log", lines: 8) +
            logger.tail("worker.log", lines: 8) +
            logger.tail("install.log", lines: 8)
        ).suffix(18).joined(separator: "\n")

        return """
        SPP Audio Studio Diagnostic Report
        Version: \(appVersion)
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        Architecture: \(architectureName)

        Core:
        Bundled Python Core: \(pythonOK ? "OK" : "MISSING")
        Environment Ready: \(doctorOK ? "YES" : "NO")
        Format Converter: \((doctorChecks["format_converter_binary"] ?? false) ? "OK" : "MISSING")

        Qwen:
        Model: \(qwenInstalled ? "Installed" : "Missing")
        Runtime: \(qwenRuntimeInstalled ? "Installed" : "Missing")
        Runtime Source: \(qwenRuntimeSource)

        Mel-Deux:
        Model: \(melInstalled ? "Installed" : "Missing")
        Runtime: \(separatorInstalled ? "Installed" : "Missing")
        Runtime Source: \(separatorSource)
        FFmpeg: \((doctorChecks["mel_ffmpeg"] ?? false) ? "OK" : "Missing")

        Last Task:
        \(lastTaskSummary)

        Last Error:
        \(lastError.isEmpty ? "None" : logger.sanitize(lastError))

        Recent Log:
        \(recent.isEmpty ? "No recent log entries." : recent)
        """
    }

    func copyDiagnosticReport() {
        copyToPasteboard(makeDiagnosticReport())
        diagnosticStatus = "诊断报告已复制"
        logger.append("app.log", "diagnostic report copied")
    }

    func copyLastError() {
        let text = lastError.isEmpty ? "SPP Audio Studio：暂无最近错误。" : logger.sanitize(lastError)
        copyToPasteboard(text)
        diagnosticStatus = "最近错误已复制"
        logger.append("app.log", "last error copied")
    }

    func copyErrorText(_ text: String) {
        copyToPasteboard(logger.sanitize(text))
        diagnosticStatus = "错误信息已复制"
        logger.append("app.log", "task error copied")
    }

    func openLogFolder() {
        try? FileManager.default.createDirectory(at: logger.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(logger.directory)
        diagnosticStatus = "已打开日志文件夹"
    }

    func reveal(_ path: String?) {
        guard let path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

@main
struct SPPAudioStudioApp: App {
    @StateObject private var state = AppState()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .frame(minWidth: 1280, minHeight: 760)
                .preferredColorScheme(.light)
                .onAppear {
                    state.refreshDoctor()
                    state.refreshModels()
                    state.seedDefaultVoice()
                }
        }
        .windowStyle(.automatic)
    }
}
struct RootView: View {
    @State private var selection: SidebarItem? = .workbench

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                SidebarBrandView()
                Divider()

                List(SidebarItem.allCases, selection: $selection) { item in
                    Label(item.rawValue, systemImage: item.icon)
                        .tag(item)
                        .font(.system(size: 14, weight: .medium))
                        .padding(.vertical, 6)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .layoutPriority(1)

                SidebarFooterView()
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .navigationSplitViewColumnWidth(min: 200, ideal: 212)
        } detail: {
            Group {
                switch selection ?? .workbench {
                case .workbench: WorkbenchView(selection: $selection)
                case .convert: FileToolView(mode: .convert, title: "格式转换", subtitle: "特殊格式 → 原始 MP3 / FLAC")
                case .separate: FileToolView(mode: .separate, title: "人声分离", subtitle: "Mel-Deux · 去人声 / 提取人声 / 双轨输出")
                case .clone: VoiceCloneView()
                case .environment: EnvironmentView()
                }
            }
            .font(AppUI.body)
            .controlSize(.large)
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
            .padding(.top, 48)
        }
    }
}

struct SidebarBrandView: View {
    private var appIcon: NSImage? {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") else { return nil }
        return NSImage(contentsOf: url)
    }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let appIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.none)
                } else {
                    Image(systemName: "waveform.badge.plus")
                        .resizable()
                        .scaledToFit()
                        .padding(8)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .scaledToFit()
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text("SPP Audio Studio")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Text("1.0 · Local AI")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 40)
        .padding(.bottom, 11)
    }
}

struct SidebarFooterView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SidebarFooterRow(
                title: "首次使用",
                detail: "先到「模型与环境」完成模型与运行环境检查。"
            )
            Divider()
            SidebarFooterRow(
                title: "免责声明",
                detail: "仅处理你有权使用的音频与声音。"
            )
        }
        .padding(10)
        .marginCard()
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}

struct SidebarFooterRow: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
            Text(detail)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum AppUI {
    static let pageTitle = Font.system(size: 32, weight: .bold)
    static let sectionTitle = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 14)
    static let label = Font.system(size: 13, weight: .semibold)
    static let caption = Font.system(size: 12)
    static let radius: CGFloat = 12
    static let formLabelWidth: CGFloat = 96
    static let formControlWidth: CGFloat = 520
    static let formCardWidth: CGFloat = 670
}

private struct AppCardModifier: ViewModifier {
    let interactive: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                hovering && interactive
                    ? Color.primary.opacity(0.035)
                    : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: AppUI.radius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppUI.radius)
                    .strokeBorder(
                        hovering && interactive
                            ? Color.accentColor.opacity(0.28)
                            : Color(nsColor: .separatorColor)
                    )
            )
            .shadow(
                color: .black.opacity(hovering && interactive ? 0.075 : 0.035),
                radius: hovering && interactive ? 9 : 5,
                x: 0,
                y: 2
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct AppInputModifier: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        hovering ? Color.accentColor.opacity(0.42) : Color(nsColor: .separatorColor),
                        lineWidth: hovering ? 1.2 : 1
                    )
            )
            .shadow(color: .black.opacity(hovering ? 0.055 : 0.025), radius: 4, x: 0, y: 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private extension View {
    func appCard(interactive: Bool = false) -> some View {
        modifier(AppCardModifier(interactive: interactive))
    }

    func appInputSurface() -> some View {
        modifier(AppInputModifier())
    }

    func marginCard() -> some View {
        appCard()
    }
}

struct FormRow<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(title)
                .font(AppUI.label)
                .frame(width: AppUI.formLabelWidth, alignment: .trailing)

            content
                .frame(width: AppUI.formControlWidth, alignment: .leading)
        }
        .frame(width: AppUI.formLabelWidth + 14 + AppUI.formControlWidth, alignment: .leading)
    }
}

private let supportedAudioExtensions: Set<String> = [
    "ncm", "mp3", "flac", "wav", "m4a", "aac", "aif", "aiff", "caf"
]

private func droppedFileURL(from item: Any?) -> URL? {
    if let url = item as? URL { return url }
    if let nsurl = item as? NSURL { return nsurl as URL }
    if let data = item as? Data {
        return URL(dataRepresentation: data, relativeTo: nil)
    }
    if let text = item as? String {
        if let url = URL(string: text), url.isFileURL { return url }
        return URL(fileURLWithPath: text)
    }
    return nil
}

private func isSupportedAudio(_ url: URL) -> Bool {
    supportedAudioExtensions.contains(url.pathExtension.lowercased())
}

private func isSupported(_ url: URL, for mode: ToolMode) -> Bool {
    guard isSupportedAudio(url) else { return false }
    let ext = url.pathExtension.lowercased()
    switch mode {
    case .convert:
        return ext == "ncm"
    case .separate:
        return ext != "ncm"
    case .convertAndSeparate:
        return true
    }
}

struct OutputDestinationControls: View {
    @Binding var mode: String
    @Binding var directory: String
    let primaryValue: String
    let primaryLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FormRow("导出位置") {
                Picker("", selection: $mode) {
                    Text(primaryLabel).tag(primaryValue)
                    Text("自定义目录").tag("custom")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
            }

            if mode == "custom" {
                FormRow("") {
                    HStack(spacing: 10) {
                        Text(directory.isEmpty ? "还没选择目录" : directory)
                            .font(AppUI.caption)
                            .foregroundStyle(directory.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                        Spacer()
                        Button("选择目录…") { chooseDirectory() }
                            .controlSize(.large)
                    }
                    .frame(maxWidth: 520)
                }
            }
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            directory = url.path
        }
    }
}

struct WorkbenchView: View {
    @Binding var selection: SidebarItem?
    @EnvironmentObject var state: AppState
    @State private var files: [URL] = []
    @State private var mode: ToolMode = .convertAndSeparate
    @State private var isTargeted = false
    @State private var isDropHovering = false
    @AppStorage("workbench.outputMode") private var outputMode = "beside"
    @AppStorage("workbench.outputDir") private var outputDir = ""
    @AppStorage("workbench.keep") private var keep = "instrumental"

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 20) {
                HeaderBlock(title: "音频工作台", subtitle: "转换音乐、人声分离、克隆声音。常用操作尽量一处完成。")
            if !state.qwenInstalled || !state.melInstalled || !state.qwenRuntimeInstalled || !state.separatorInstalled {
                HStack(spacing: 14) {
                    Image(systemName: "arrow.down.circle")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("首次使用：安装模型和运行环境")
                            .font(AppUI.sectionTitle)
                        Text("声音克隆需要 Qwen；人声分离需要 Mel。请到「模型与环境」完成对应安装。")
                            .font(AppUI.body)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("前往安装") { selection = .environment }
                        .buttonStyle(.borderedProminent)
                }
                .padding(16)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
            }
            VStack(alignment: .leading, spacing: 14) {
                FormRow("模式") {
                    Picker("", selection: $mode) {
                        ForEach(ToolMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                }

                if mode != .convert {
                    FormRow("分离输出") {
                        Picker("", selection: $keep) {
                            Text("仅伴奏（去人声）").tag("instrumental")
                            Text("仅人声").tag("vocals")
                            Text("人声 + 伴奏").tag("both")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                    }
                }

                OutputDestinationControls(
                    mode: $outputMode,
                    directory: $outputDir,
                    primaryValue: "beside",
                    primaryLabel: "源文件旁边"
                )
            }
            .padding(18)
            .frame(width: AppUI.formCardWidth, alignment: .leading)
            .appCard()

            dropZone
            HStack {
                Button("选择文件…") { chooseFiles() }
                Button("生成") {
                    state.process(
                        files,
                        mode: mode,
                        outputMode: outputMode,
                        customOutputDir: outputDir,
                        keep: keep
                    )
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(files.isEmpty || (outputMode == "custom" && outputDir.isEmpty))
                if !files.isEmpty {
                    Button("清空列表") { files.removeAll() }
                }
                Spacer()
                statusBadge
            }
            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("待处理").font(AppUI.sectionTitle)
                    ForEach(files, id: \.path) { url in
                        HStack {
                            Image(systemName: url.pathExtension.lowercased() == "ncm" ? "music.note.list" : "waveform")
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Text(url.pathExtension.uppercased()).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            TaskSidebarView(modes: Set([
                ToolMode.convert.rawValue,
                ToolMode.separate.rawValue,
                ToolMode.convertAndSeparate.rawValue
            ]))
        }
    }

    private var statusBadge: some View {
        Label(state.doctorOK ? "本地引擎就绪" : "环境需检查",
              systemImage: state.doctorOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(state.doctorOK ? .green : .orange)
            .font(AppUI.body)
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 18)
            .fill(
                isTargeted
                    ? Color.accentColor.opacity(0.12)
                    : (isDropHovering ? Color.primary.opacity(0.025) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(
                        isTargeted
                            ? Color.accentColor
                            : (isDropHovering ? Color.accentColor.opacity(0.30) : Color(nsColor: .separatorColor)),
                        style: StrokeStyle(lineWidth: 1.2, dash: [8, 7])
                    )
            )
            .shadow(color: .black.opacity(isDropHovering ? 0.05 : 0.025), radius: 6, x: 0, y: 2)
            .overlay(
                VStack(spacing: 9) {
                    Image(systemName: "plus.circle").font(.system(size: 32, weight: .light))
                    Text("把特殊格式 / FLAC / MP3 / WAV / M4A 拖到这里").font(AppUI.sectionTitle)
                    Text(mode == .convertAndSeparate ? "特殊格式会自动先转换，再进入 Mel-Deux；普通音频直接分离。" : "支持批量加入任务队列")
                        .font(AppUI.caption).foregroundStyle(.secondary)
                }
            )
            .frame(height: 180)
            .onHover { isDropHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isDropHovering)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isTargeted) { providers in
                for provider in providers {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        guard let url = droppedFileURL(from: item), isSupported(url, for: mode) else { return }
                        DispatchQueue.main.async {
                            if !files.contains(url) { files.append(url) }
                        }
                    }
                }
                return true
            }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK {
            files = panel.urls.filter { isSupported($0, for: mode) }
        }
    }
}

struct FileToolView: View {
    @EnvironmentObject var state: AppState
    let mode: ToolMode
    let title: String
    let subtitle: String

    @State private var files: [URL] = []
    @State private var isTargeted = false
    @State private var isDropHovering = false

    @AppStorage("convert.outputMode") private var convertOutputMode = "beside"
    @AppStorage("convert.outputDir") private var convertOutputDir = ""
    @AppStorage("separate.outputMode") private var separateOutputMode = "beside"
    @AppStorage("separate.outputDir") private var separateOutputDir = ""
    @AppStorage("separate.keep") private var separateKeep = "instrumental"

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 20) {
                HeaderBlock(title: title, subtitle: subtitle)

            VStack(alignment: .leading, spacing: 14) {
                if mode == .separate {
                    FormRow("保留内容") {
                        Picker("", selection: $separateKeep) {
                            Text("仅伴奏（去人声）").tag("instrumental")
                            Text("仅人声").tag("vocals")
                            Text("人声 + 伴奏").tag("both")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                    }
                }

                OutputDestinationControls(
                    mode: outputModeBinding,
                    directory: outputDirBinding,
                    primaryValue: "beside",
                    primaryLabel: "源文件旁边"
                )
            }
            .padding(18)
            .frame(width: AppUI.formCardWidth, alignment: .leading)
            .appCard()

            RoundedRectangle(cornerRadius: 18)
                .fill(
                    isTargeted
                        ? Color.accentColor.opacity(0.12)
                        : (isDropHovering ? Color.primary.opacity(0.025) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(
                            isTargeted
                                ? Color.accentColor
                                : (isDropHovering ? Color.accentColor.opacity(0.30) : Color(nsColor: .separatorColor)),
                            style: StrokeStyle(lineWidth: 1.2, dash: [8, 7])
                        )
                )
                .shadow(color: .black.opacity(isDropHovering ? 0.05 : 0.025), radius: 6, x: 0, y: 2)
                .overlay(
                    VStack(spacing: 10) {
                        Image(systemName: mode == .convert ? "arrow.triangle.2.circlepath" : "waveform.path.ecg")
                            .font(.system(size: 34, weight: .light))
                        Text(files.isEmpty ? "把文件拖到这里" : "已选择 \(files.count) 个文件")
                            .font(AppUI.sectionTitle)
                        Text(mode == .convert
                             ? "支持批量特殊格式文件"
                             : "支持 MP3 / FLAC / WAV / M4A 等音频")
                            .font(AppUI.caption)
                            .foregroundStyle(.secondary)
                        Button("选择文件…") { chooseFiles() }
                    }
                )
                .frame(height: 190)
                .onHover { isDropHovering = $0 }
                .animation(.easeOut(duration: 0.12), value: isDropHovering)
                .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isTargeted) { providers in
                    handleDrop(providers)
                }

            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(files, id: \.path) { url in
                        HStack {
                            Image(systemName: "waveform")
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Button {
                                files.removeAll { $0 == url }
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack {
                Button("生成") {
                    state.process(
                        files,
                        mode: mode,
                        outputMode: currentOutputMode,
                        customOutputDir: currentOutputDir,
                        keep: mode == .separate ? separateKeep : "instrumental"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(files.isEmpty || (currentOutputMode == "custom" && currentOutputDir.isEmpty))

                if !files.isEmpty {
                    Button("清空") { files.removeAll() }
                }
                Spacer()
            }

                Spacer()
            }
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            TaskSidebarView(modes: Set([mode.rawValue]))
        }
    }

    private var currentOutputMode: String {
        mode == .convert ? convertOutputMode : separateOutputMode
    }

    private var currentOutputDir: String {
        mode == .convert ? convertOutputDir : separateOutputDir
    }

    private var outputModeBinding: Binding<String> {
        Binding(
            get: { currentOutputMode },
            set: {
                if mode == .convert { convertOutputMode = $0 }
                else { separateOutputMode = $0 }
            }
        )
    }

    private var outputDirBinding: Binding<String> {
        Binding(
            get: { currentOutputDir },
            set: {
                if mode == .convert { convertOutputDir = $0 }
                else { separateOutputDir = $0 }
            }
        )
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let url = droppedFileURL(from: item), isSupported(url, for: mode) else { return }
                DispatchQueue.main.async {
                    guard !self.files.contains(url) else { return }
                    self.files.append(url)
                }
            }
        }
        return true
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            files = panel.urls.filter { isSupported($0, for: mode) }
        }
    }
}

struct TaskListView: View {
    @EnvironmentObject var state: AppState
    let modes: Set<String>?

    init(modes: Set<String>? = nil) {
        self.modes = modes
    }

    private var visibleTasks: [TaskItem] {
        let filtered = state.tasks.filter { task in
            guard let modes else { return true }
            return modes.contains(task.mode)
        }
        return Array(filtered.prefix(30))
    }

    var body: some View {
        if visibleTasks.isEmpty {
            ContentUnavailableView("还没有任务", systemImage: "tray", description: Text("等待、处理中和已完成任务都会显示在这里。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(visibleTasks) { task in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 9) {
                        Image(systemName: icon(for: task.status))
                            .foregroundStyle(color(for: task.status))
                        Text(task.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Text(task.status)
                            .font(AppUI.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text(task.detail.isEmpty ? task.mode : task.detail)
                        .font(AppUI.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    HStack(spacing: 12) {
                        Text(task.mode)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Spacer()
                        if task.status == "失败" {
                            Button {
                                state.copyErrorText(task.rawError ?? task.detail)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.plain)
                            .help("复制详细报错")
                        }
                        if task.outputPath != nil {
                            Button {
                                state.togglePreview(task.outputPath)
                            } label: {
                                Image(systemName:
                                    state.previewPath == task.outputPath && state.previewIsPlaying
                                    ? "pause.circle.fill"
                                    : "play.circle"
                                )
                            }
                            .buttonStyle(.plain)
                            .help(state.previewPath == task.outputPath && state.previewIsPlaying ? "暂停试听" : "试听")

                            Button {
                                state.reveal(task.outputPath)
                            } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.plain)
                            .help("在 Finder 中显示")
                        }
                    }
                }
                .padding(.vertical, 5)
            }
            .listStyle(.inset)
        }
    }

    private func icon(for status: String) -> String {
        switch status {
        case "完成": return "checkmark.circle.fill"
        case "失败": return "xmark.circle.fill"
        case "处理中": return "hourglass.circle.fill"
        default: return "circle"
        }
    }

    private func color(for status: String) -> Color {
        switch status {
        case "完成": return .green
        case "失败": return .red
        case "处理中": return .blue
        default: return .secondary
        }
    }
}

struct TaskSidebarView: View {
    @EnvironmentObject var state: AppState
    let modes: Set<String>?

    init(modes: Set<String>? = nil) {
        self.modes = modes
    }

    private var matchingTasks: [TaskItem] {
        state.tasks.filter { task in
            guard let modes else { return true }
            return modes.contains(task.mode)
        }
    }

    private var summary: String {
        let running = matchingTasks.filter { $0.status == "处理中" }.count
        let waiting = matchingTasks.filter { $0.status == "等待中" }.count
        let history = matchingTasks.filter { $0.status == "完成" || $0.status == "失败" }.count
        if running > 0 { return "处理中 \(running) · 等待 \(waiting) · 历史 \(history)" }
        if waiting > 0 { return "等待 \(waiting) · 历史 \(history)" }
        return history > 0 ? "历史 \(history)" : "暂无任务"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("任务队列").font(AppUI.sectionTitle)
                Spacer()
                Text(summary)
                    .font(AppUI.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            TaskListView(modes: modes)
            if !state.previewStatus.isEmpty {
                Text(state.previewStatus)
                    .font(AppUI.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(width: 280, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .leading) {
            Divider()
        }
    }
}

struct HeaderBlock: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(AppUI.pageTitle)
                .tracking(-0.4)
            Text(subtitle)
                .font(AppUI.body)
                .foregroundStyle(.secondary)
        }
    }
}
struct VoiceCloneView: View {
    @EnvironmentObject var state: AppState
    @State private var selectedVoice: String?
    @State private var temporaryRef: URL?
    @State private var temporaryRefText = ""
    @State private var referencePreviewRequestedPath: String?
    @State private var text = "大家好，我是宋盼盼。这是一段 SPP Audio Studio 的声音克隆测试。如果你能自然地听到这句话，说明人声模板、模型和本地推理都已经正常工作。"
    @State private var showAdd = false
    @State private var pendingDeleteVoice: VoiceTemplate?
    @State private var hoveredVoiceID: String?
    @State private var temporaryRefHovered = false
    @AppStorage("clone.outputMode") private var outputMode = "default"
    @AppStorage("clone.outputDir") private var outputDir = ""

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                    HeaderBlock(title: "声音克隆", subtitle: "常用人声保存一次，以后选模板、粘文案、直接生成。")
                Spacer()
                Button("＋ 新建人声模板") { showAdd = true }
            }

            HStack(spacing: 14) {
                Text("常用人声").font(AppUI.sectionTitle)
                if let source = selectedReferenceAudio {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform")
                            .foregroundStyle(.secondary)
                        Text(source.title)
                            .font(AppUI.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if FileManager.default.fileExists(atPath: source.path) {
                            Button {
                                referencePreviewRequestedPath = source.path
                                state.togglePreview(source.path)
                            } label: {
                                Label(
                                    state.previewPath == source.path && state.previewIsPlaying ? "暂停" : "试听",
                                    systemImage: state.previewPath == source.path && state.previewIsPlaying
                                        ? "pause.fill" : "play.fill"
                                )
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("试听当前参考音：\(source.title)")
                        } else {
                            Label("音频缺失", systemImage: "exclamationmark.triangle")
                                .font(AppUI.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: 360, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor),
                                in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color(nsColor: .separatorColor)))
                } else if selectedTemplate != nil {
                    Text("参考音不可用")
                        .font(AppUI.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if let source = selectedReferenceAudio,
               referencePreviewRequestedPath == source.path,
               (state.previewStatus.hasPrefix("试听失败") ||
                state.previewStatus == "试听文件不存在") {
                Text(state.previewStatus)
                    .font(AppUI.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(state.voices) { voice in
                        voiceCard(voice)
                    }
                    Button {
                        chooseTemporaryRef()
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: "plus.circle").font(.title2)
                            Text("临时参考音").font(AppUI.sectionTitle)
                            Text(temporaryRef?.lastPathComponent ?? "偶尔用的声音，不保存模板")
                                .font(AppUI.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .frame(width: 180, height: 102, alignment: .leading)
                        .padding(15)
                        .background(
                            temporaryRefHovered ? Color.primary.opacity(0.035) : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 14)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(
                                    temporaryRefHovered ? Color.accentColor.opacity(0.30) : Color(nsColor: .separatorColor)
                                )
                        )
                        .shadow(color: .black.opacity(temporaryRefHovered ? 0.07 : 0.035), radius: temporaryRefHovered ? 9 : 5, x: 0, y: 2)
                    }
                    .buttonStyle(.plain)
                    .onHover { temporaryRefHovered = $0 }
                    .animation(.easeOut(duration: 0.12), value: temporaryRefHovered)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Label("参考音建议", systemImage: "waveform")
                    .font(AppUI.sectionTitle)
                    .foregroundStyle(.primary)
                Text("推荐 5–15 秒、单人清晰说话、少背景音乐和回声。支持 WAV、M4A、MP3，也可选 FLAC、AAC、AIFF 或 CAF。")
                Text("参考音里的原话要与音频一致；安装 Whisper 后可以留空自动转写。")
            }
            .font(AppUI.body)
            .foregroundStyle(.secondary)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .appCard(interactive: true)

            if temporaryRef != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("临时参考音的原话").font(AppUI.sectionTitle)
                    TextField("输入参考音频里说的话", text: $temporaryRefText, axis: .vertical)
                        .lineLimit(2...4)
                        .textFieldStyle(.plain)
                        .font(AppUI.body)
                        .padding(10)
                        .appInputSurface()
                    Text("未配置 Whisper 时需填写。这里填写参考音说的话，不是要生成的文案。")
                        .font(AppUI.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("生成文案").font(AppUI.sectionTitle)
            Text("克隆结果偶尔会有波动，可以多生成两版挑选；文案较长时建议分成两段生成。")
                .font(AppUI.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(12)
                .appInputSurface()
                .frame(minHeight: 200)

            VStack(alignment: .leading, spacing: 12) {
                FormRow("导出位置") {
                    Picker("", selection: $outputMode) {
                        Text("App 默认目录").tag("default")
                        if temporaryRef != nil {
                            Text("参考音频旁边").tag("reference")
                        }
                        Text("自定义目录").tag("custom")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                }

                if outputMode == "custom" {
                    FormRow("") {
                        HStack(spacing: 10) {
                            Text(outputDir.isEmpty ? "还没选择目录" : outputDir)
                                .font(AppUI.caption)
                                .foregroundStyle(outputDir.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                                .textSelection(.enabled)
                            Spacer()
                            Button("选择目录…") { chooseOutputDirectory() }
                                .controlSize(.large)
                        }
                        .frame(maxWidth: 520)
                    }
                }
            }
            .padding(16)
            .appCard()

            HStack(spacing: 12) {
                Button {
                    let id = temporaryRef == nil ? effectiveVoiceID : nil
                    state.clone(
                        templateID: id,
                        temporaryRef: temporaryRef,
                        temporaryRefText: temporaryRefText,
                        text: text,
                        outputDir: effectiveCloneOutputDir
                    )
                } label: {
                    Label("生成", systemImage: "waveform.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(outputMode == "custom" && outputDir.isEmpty)

                if let output = state.lastVoiceOutput {
                    Button {
                        state.togglePreview(output)
                    } label: {
                        Label(
                            state.previewPath == output && state.previewIsPlaying ? "暂停" : "试听",
                            systemImage: state.previewPath == output && state.previewIsPlaying
                                ? "pause.fill"
                                : "play.fill"
                        )
                    }
                    Button("在 Finder 中显示") { state.reveal(output) }
                }
                Text(state.voiceStatus).font(AppUI.caption).foregroundStyle(.secondary)
                Spacer()
            }

            if let selected = selectedTemplate {
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("当前模板：\(selected.name)").font(AppUI.sectionTitle)
                        if !selected.referenceText.isEmpty {
                            Text("参考文本：\(selected.referenceText)")
                                .font(AppUI.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if !selected.note.isEmpty {
                            Text(selected.note).font(AppUI.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if !selected.isBundled {
                        Button("删除模板", role: .destructive) {
                            pendingDeleteVoice = selected
                        }
                    }
                    if !selected.isDefault {
                        Button("设为默认") { state.setDefaultVoice(selected.id) }
                    } else {
                        Label("默认", systemImage: "pin.fill").foregroundStyle(.secondary)
                    }
                }
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
            .padding(.trailing, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            TaskSidebarView(modes: Set(["声音克隆"]))
        }
        .sheet(isPresented: $showAdd) {
            AddVoiceSheet(isPresented: $showAdd)
                .environmentObject(state)
        }
        .confirmationDialog(
            "删除人声模板？",
            isPresented: Binding(
                get: { pendingDeleteVoice != nil },
                set: { if !$0 { pendingDeleteVoice = nil } }
            ),
            presenting: pendingDeleteVoice
        ) { voice in
            Button("删除「\(voice.name)」", role: .destructive) {
                stopSelectedReferencePreviewIfNeeded()
                state.deleteVoice(voice.id)
                if selectedVoice == voice.id { selectedVoice = nil }
                pendingDeleteVoice = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteVoice = nil
            }
        } message: { _ in
            Text("只会删除 SPP Audio Studio 保存的模板副本，不会删除你原始的参考音频。")
        }
        .onAppear {
            state.refreshVoices()
            if selectedVoice == nil { selectedVoice = effectiveVoiceID }
            if outputMode == "reference" && temporaryRef == nil { outputMode = "default" }
        }
    }

    private var effectiveVoiceID: String? {
        selectedVoice ?? state.voices.first(where: { $0.isDefault })?.id ?? state.voices.first?.id
    }

    private var selectedTemplate: VoiceTemplate? {
        guard temporaryRef == nil, let id = effectiveVoiceID else { return nil }
        return state.voices.first(where: { $0.id == id })
    }

    private var selectedReferenceAudio: (title: String, path: String)? {
        if let reference = temporaryRef {
            return ("临时 · " + reference.lastPathComponent, reference.path)
        }
        guard let template = selectedTemplate,
              let path = template.referenceAudioPath else { return nil }
        return (template.name, path)
    }

    private func stopSelectedReferencePreviewIfNeeded() {
        if let path = selectedReferenceAudio?.path, state.previewPath == path {
            state.stopPreview()
        }
        referencePreviewRequestedPath = nil
    }

    private var effectiveCloneOutputDir: String {
        if outputMode == "custom" {
            return outputDir
        }
        if outputMode == "reference", let ref = temporaryRef {
            return ref.deletingLastPathComponent().path
        }
        return ""
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            outputDir = url.path
        }
    }

    private func chooseTemporaryRef() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url,
           isSupportedAudio(url), url.pathExtension.lowercased() != "ncm" {
            stopSelectedReferencePreviewIfNeeded()
            temporaryRef = url
            temporaryRefText = ""
            selectedVoice = nil
        }
    }
    private func voiceCard(_ voice: VoiceTemplate) -> some View {
        let active = temporaryRef == nil && effectiveVoiceID == voice.id
        return Button {
            stopSelectedReferencePreviewIfNeeded()
            temporaryRef = nil
            selectedVoice = voice.id
            if outputMode == "reference" { outputMode = "default" }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 34, height: 34)
                        .overlay(Text(String(voice.name.prefix(1))).fontWeight(.bold))
                    Spacer()
                    if voice.isDefault {
                        Image(systemName: "pin.fill").font(AppUI.caption).foregroundStyle(.secondary)
                    }
                }
                Text(voice.name).font(AppUI.sectionTitle).lineLimit(1)
                Text(voice.note.isEmpty ? "Qwen TTS 人声模板" : voice.note)
                    .font(AppUI.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 180, height: 102, alignment: .leading)
            .padding(15)
            .background(
                active
                    ? Color.accentColor.opacity(0.13)
                    : (hoveredVoiceID == voice.id ? Color.primary.opacity(0.035) : Color(nsColor: .controlBackgroundColor)),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(
                        active
                            ? Color.accentColor.opacity(0.75)
                            : (hoveredVoiceID == voice.id ? Color.accentColor.opacity(0.30) : Color(nsColor: .separatorColor))
                    )
            )
            .shadow(
                color: .black.opacity(hoveredVoiceID == voice.id ? 0.07 : 0.035),
                radius: hoveredVoiceID == voice.id ? 9 : 5,
                x: 0,
                y: 2
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredVoiceID = hovering ? voice.id : nil
        }
        .animation(.easeOut(duration: 0.12), value: hoveredVoiceID)
    }
}

struct AddVoiceSheet: View {
    @EnvironmentObject var state: AppState
    @Binding var isPresented: Bool
    @State private var name = ""
    @State private var refText = ""
    @State private var note = ""
    @State private var refURL: URL?
    @State private var makeDefault = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新建人声模板").font(.title2.bold())
            TextField("模板名称，例如：盼盼 · 自然口播", text: $name)
            HStack {
                Text(refURL?.lastPathComponent ?? "还没选择参考音")
                    .foregroundStyle(refURL == nil ? .secondary : .primary)
                    .lineLimit(1)
                Spacer()
                Button("选择参考音…") { chooseRef() }
            }
            TextField("参考音频里说了什么", text: $refText)
            Text("未配置 Whisper 时需填写参考音频的原话。")
                .font(AppUI.caption)
                .foregroundStyle(.secondary)
            TextField("备注，例如：日常短视频 / 轻松自然", text: $note)
            Toggle("设为默认人声", isOn: $makeDefault)
            Spacer()
            HStack {
                Spacer()
                Button("取消") { isPresented = false }
                Button("保存模板") {
                    if let refURL, !name.trimmingCharacters(in: .whitespaces).isEmpty {
                        state.saveVoice(name: name, ref: refURL, refText: refText, note: note, makeDefault: makeDefault)
                        isPresented = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(refURL == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520, height: 330)
    }

    private func chooseRef() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url,
           isSupportedAudio(url), url.pathExtension.lowercased() != "ncm" {
            refURL = url
        }
    }
}

struct EnvironmentView: View {
    @EnvironmentObject var state: AppState

    private let labels: [String: String] = [
        "bundled_python_core": "App 内置 Python Core",
        "format_converter_binary": "本地格式转换器",
        "qwen_runtime": "Qwen / MLX Runtime",
        "qwen_model": "Qwen3-TTS 模型",
        "qwen_bridge": "Qwen 桥接层",
        "mel_runtime": "Mel Separator Runtime",
        "mel_model": "Mel-Deux 模型",
        "mel_config": "Mel-Deux 配置",
        "mel_ffmpeg": "Mel-Deux FFmpeg",
        "asr_optional": "Whisper 自动转写（可选）"
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    HeaderBlock(title: "模型与环境", subtitle: "本机已有模型可直接链接；新机器可由 App 下载并管理。")
                    Spacer()
                    Button("重新检查") {
                        state.refreshDoctor()
                        state.refreshModels()
                    }
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("一键安装全部组件").font(AppUI.sectionTitle)
                        Text("依次安装 Qwen、Mel 和 Whisper 的模型与运行环境；已安装的项目会跳过。约需 4 GB 模型空间。")
                            .font(AppUI.caption).foregroundStyle(.secondary)
                        if !state.batchProgress.isEmpty {
                            Text(state.batchProgress).font(AppUI.caption).foregroundStyle(.secondary)
                                .lineLimit(3).textSelection(.enabled)
                        }
                    }
                    Spacer(minLength: 8)
                    Button {
                        state.installAllComponents()
                    } label: {
                        if state.batchBusy { ProgressView().controlSize(.small) }
                        Text(state.batchBusy ? "安装中…" : "一键下载并安装")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.batchBusy || state.modelBusy != nil || state.runtimeBusy != nil)
                }
                .padding(16)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))

                HStack(spacing: 10) {
                    Image(systemName: state.doctorOK ? "checkmark.seal.fill" : (state.coreReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"))
                        .foregroundStyle(state.doctorOK ? .green : (state.coreReady ? .green : .orange))
                        .font(.title2)
                    Text(state.doctorOK
                         ? "当前环境全部就绪"
                         : (state.coreReady ? "App 核心已就绪，AI 组件待安装" : "核心组件需要处理"))
                        .font(AppUI.sectionTitle)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Picker("其他组件下载源", selection: Binding(
                            get: { state.downloadSource },
                            set: { state.setDownloadSource($0) }
                        )) {
                            Text("自动（镜像优先）").tag("auto")
                            Text("镜像优先").tag("mirror")
                            Text("官方优先").tag("official")
                        }
                        .pickerStyle(.menu)
                        .frame(width: 230)

                        Text("Qwen / Whisper 自动选 ModelScope，失败后回退至固定版本镜像／官方源")
                            .font(AppUI.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(alignment: .top, spacing: 14) {
                    modelCard(
                        kind: "qwen",
                        title: "Qwen3-TTS 1.7B 8bit",
                        subtitle: "声音克隆 · MLX · 多源校验下载",
                        size: "约 3.1 GB",
                        license: "Apache-2.0",
                        installed: state.qwenInstalled,
                        source: state.qwenModelSource,
                        path: state.qwenModelPath
                    )
                    modelCard(
                        kind: "mel",
                        title: "Mel-Deux",
                        subtitle: "人声 / 伴奏分离",
                        size: "约 435 MB",
                        license: "CC BY-NC 4.0",
                        installed: state.melInstalled,
                        source: state.melModelSource,
                        path: state.melModelPath
                    )
                }

                modelCard(
                    kind: "whisper",
                    title: "Whisper large-v3-turbo Q4（可选）",
                    subtitle: "临时参考音自动转写 · MLX 4-bit · 多源校验下载",
                    size: "约 442 MB",
                    license: "模型条款见 Hugging Face",
                    installed: state.whisperInstalled,
                    source: state.whisperModelSource,
                    path: state.whisperModelPath
                )

                runtimeCard

                if !state.modelStatusMessage.isEmpty {
                    Text(state.modelStatusMessage)
                        .font(AppUI.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("诊断与日志").font(AppUI.sectionTitle)
                        Spacer()
                        if !state.diagnosticStatus.isEmpty {
                            Text(state.diagnosticStatus)
                                .font(AppUI.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("群测遇到问题时，优先点“复制诊断报告”直接发给开发者。报告默认隐藏用户名、完整路径和声音克隆文案。")
                        .font(AppUI.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("复制诊断报告") { state.copyDiagnosticReport() }
                            .buttonStyle(.borderedProminent)
                        Button("复制最近错误") { state.copyLastError() }
                            .disabled(state.lastError.isEmpty)
                        Button("打开日志文件夹") { state.openLogFolder() }
                    }
                }
                .padding(16)
                .appCard(interactive: true)

                Divider()

                DisclosureGroup("环境详细检查") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 245), spacing: 12)], spacing: 12) {
                        ForEach(state.doctorChecks.keys.sorted(), id: \.self) { key in
                            let ok = state.doctorChecks[key] ?? false
                            HStack {
                                Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(ok ? .green : .red)
                                Text(labels[key] ?? key)
                                Spacer()
                                Text(ok ? "已就绪" : "缺失")
                                    .font(AppUI.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                            .appCard(interactive: true)
                        }
                    }
                    .padding(.top, 10)
                }

                Text("说明：模型下载到 App 自己的 Models 目录；可在模型卡片展开手动下载说明。只接受符合固定大小与 SHA-256 的文件；“链接本地”仅记录路径，不移动原模型。")
                    .font(AppUI.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { state.refreshModels() }
    }

    private func modelCard(
        kind: String,
        title: String,
        subtitle: String,
        size: String,
        license: String,
        installed: Bool,
        source: String,
        path: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(AppUI.sectionTitle)
                    Text(subtitle).font(AppUI.caption).foregroundStyle(.secondary)
                }
                Spacer()
                statusPill(installed: installed, source: source)
            }

            HStack(spacing: 16) {
                Label(size, systemImage: "internaldrive")
                Text(license)
            }
            .font(AppUI.caption)
            .foregroundStyle(.secondary)

            Text(path.isEmpty ? "尚未配置" : path)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)

            HStack {
                Button {
                    state.downloadModel(kind)
                } label: {
                    if state.modelBusy == kind {
                        ProgressView().controlSize(.small)
                        Text("下载中…")
                    } else {
                        Text(installed && source == "managed" ? "重新下载" : "下载到 App")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.modelBusy != nil || state.batchBusy)

                Button("链接本地…") { chooseModelFolder(kind: kind) }
                    .disabled(state.modelBusy != nil || state.batchBusy)
            }

            DisclosureGroup("手动下载与存放位置") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("下载完整模型时需保留全部配置文件及子目录；只放 model.safetensors 不足以完成安装。已经下载的正确文件会被自动校验并跳过，缺少的文件可再点上方下载补齐。")
                        .font(AppUI.caption)
                        .foregroundStyle(.secondary)
                    Text(managedModelFolder(kind).path)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 8)], spacing: 8) {
                        Button("复制主文件地址") { copyModelURLs(kind: kind, all: false) }
                        Button("复制全部文件地址") { copyModelURLs(kind: kind, all: true) }
                        Button("打开存放目录") { openManagedModelFolder(kind) }
                        Button("复制目录路径") { copyText(managedModelFolder(kind).path) }
                    }
                    .font(AppUI.caption)
                    .buttonStyle(.bordered)
                }
                .padding(.top, 6)
            }
            .font(AppUI.caption)

            if state.modelBusy == kind {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(state.modelStatusMessage.isEmpty ? "正在下载并校验模型…" : state.modelStatusMessage)
                        .font(AppUI.caption.weight(.medium))
                    Spacer()
                    Text("请保持窗口开启")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard(interactive: true)
    }

    private var runtimeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("推理运行环境").font(AppUI.sectionTitle)
                Spacer()
                Text(runtimeSummary)
                    .font(AppUI.caption)
                    .foregroundStyle((state.qwenRuntimeInstalled && state.separatorInstalled) ? .green : .orange)
            }

            Text("App 自带 Python Core，不需要 Xcode Command Line Tools。Qwen / Mel 的推理依赖可以在这里一次安装，安装完成后离线使用。")
                .font(AppUI.caption)
                .foregroundStyle(.secondary)

            HStack {
                Label("Qwen / MLX：\(sourceLabel(state.qwenRuntimeSource))",
                      systemImage: state.qwenRuntimeInstalled ? "checkmark.circle.fill" : "xmark.circle")
                Spacer()
                if !state.qwenRuntimeInstalled {
                    Button {
                        state.installRuntime("qwen")
                    } label: {
                        if state.runtimeBusy == "qwen" {
                            ProgressView().controlSize(.small)
                            Text("安装中…")
                        } else {
                            Text("安装 Qwen Runtime")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.runtimeBusy != nil || state.batchBusy)
                }
            }

            HStack {
                Label("Mel Separator：\(sourceLabel(state.separatorSource))",
                      systemImage: state.separatorInstalled ? "checkmark.circle.fill" : "xmark.circle")
                Spacer()
                if !state.separatorInstalled {
                    Button {
                        state.installRuntime("mel")
                    } label: {
                        if state.runtimeBusy == "mel" {
                            ProgressView().controlSize(.small)
                            Text("安装中…")
                        } else {
                            Text("安装 Mel Runtime")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.runtimeBusy != nil || state.batchBusy)
                }
            }

            HStack {
                Label("Whisper ASR（可选）：\(sourceLabel(state.asrRuntimeSource))",
                      systemImage: state.asrRuntimeInstalled ? "checkmark.circle.fill" : "xmark.circle")
                Spacer()
                if !state.asrRuntimeInstalled {
                    Button { state.installRuntime("asr") } label: {
                        if state.runtimeBusy == "asr" {
                            ProgressView().controlSize(.small)
                            Text("安装中…")
                        } else {
                            Text("安装 Whisper Runtime")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.runtimeBusy != nil || state.batchBusy)
                }
            }

            Text("运行环境安装会使用 App 内置 Python 和预编译包，不要求用户安装 Homebrew、Xcode 或系统 Python。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .appCard(interactive: true)
    }

    private var runtimeSummary: String {
        (state.qwenRuntimeInstalled && state.separatorInstalled) ? "已就绪" : "需要安装"
    }

    private func statusPill(installed: Bool, source: String) -> some View {
        Text(installed ? sourceLabel(source) : "未安装")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .foregroundStyle(installed ? .green : .orange)
    }

    private func sourceLabel(_ source: String) -> String {
        switch source {
        case "linked": return "已链接本机"
        case "managed": return "App 管理"
        case "legacy": return "自动发现本机"
        default: return "未配置"
        }
    }

    private func managedModelFolder(_ kind: String) -> URL {
        let models = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SPP Audio Studio/Models", isDirectory: true)
        let folder = kind == "qwen" ? "Qwen3-TTS-12Hz-1.7B-Base-8bit"
                   : (kind == "mel" ? "Mel-Deux" : "whisper-turbo-q4")
        return models.appendingPathComponent(folder, isDirectory: true)
    }

    private func copyText(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        state.modelStatusMessage = "已复制到剪贴板"
    }

    private func copyModelURLs(kind: String, all: Bool) {
        let repo: String
        let revision: String
        let paths: [String]
        switch kind {
        case "qwen":
            repo = "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-8bit"
            revision = "e7dd0585652209fa0d7783659aad4e8a324de11c"
            paths = [
                "model.safetensors", "config.json", "generation_config.json",
                "merges.txt", "model.safetensors.index.json",
                "preprocessor_config.json", "speech_tokenizer/config.json",
                "speech_tokenizer/configuration.json", "speech_tokenizer/model.safetensors",
                "speech_tokenizer/preprocessor_config.json", "tokenizer_config.json",
                "vocab.json"
            ]
        case "mel":
            repo = "becruily/mel-band-roformer-deux"
            revision = "2da74427d682a3df47a774378fc24d7a1a0cdaad"
            paths = ["becruily_deux.ckpt", "config_deux_becruily.yaml"]
        default:
            repo = "mlx-community/whisper-large-v3-turbo-q4"
            revision = "660c343bbf4e52ac257f0b7d952e5388e6f93bef"
            paths = ["weights.npz", "config.json"]
        }
        let selected = all ? paths : Array(paths.prefix(1))
        let text = selected.map { relative in
            let url = "https://huggingface.co/\(repo)/resolve/\(revision)/\(relative)?download=true"
            return all ? "\(relative)\n\(url)" : url
        }.joined(separator: "\n\n")
        copyText(text)
    }

    private func openManagedModelFolder(_ kind: String) {
        let folder = managedModelFolder(kind)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch {
            state.modelStatusMessage = "打开模型目录失败：\(error.localizedDescription)"
        }
    }

    private func chooseModelFolder(kind: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "链接"
        panel.message = kind == "qwen"
            ? "选择 Qwen3-TTS-12Hz-1.7B-Base-8bit 模型目录"
            : "选择包含 becruily_deux.ckpt 的 Mel-Deux 模型目录"
        if panel.runModal() == .OK, let url = panel.url {
            state.linkModel(kind: kind, url: url)
        }
    }
}
