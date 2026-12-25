import SwiftUI
import Foundation
import AppKit
import AVFoundation
import UniformTypeIdentifiers

enum StudioPage: String, CaseIterable, Identifiable {
    case workbench = "工作台"
    case convert = "格式转换"
    case separate = "人声分离"
    case clone = "声音克隆"
    case environment = "模型与环境"
    case resolve = "达芬奇"

    init?(url: URL) {
        guard url.absoluteString == "spp-audio-studio://resolve" else { return nil }
        self = .resolve
    }

    var acceptsFiles: Bool {
        self == .workbench || self == .convert || self == .separate
    }

    var id: String { rawValue }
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
    var stems: [String: String] = [:]

    var outputs: [(label: String, path: String)] {
        let tracks = [("instrumental", "伴奏"), ("vocals", "人声")].compactMap { key, label in
            stems[key].map { (label, $0) }
        }
        return tracks.isEmpty ? outputPath.map { [("试听", $0)] } ?? [] : tracks
    }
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


final class AppState: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var tasks: [TaskItem] = []
    @Published var doctorChecks: [String: Bool] = [:]
    @Published var coreReady = false
    @Published var checking = false
    @Published var modelsLoaded = false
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
        logger.$latest.assign(to: &$lastError)
        logger.$writeIssue.assign(to: &$diagnosticStatus)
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
                let raw = failed && !detail.isEmpty ? self.logger.sanitize(detail) : nil
                if let raw { detail = Self.friendlyErrorMessage(raw) }
                if detail.isEmpty { detail = failed ? "历史任务失败" : "历史记录" }
                if let time = item["time"] as? String, !time.isEmpty {
                    detail += " · " + time.replacingOccurrences(of: "T", with: " ")
                }
                let stems = (item["stems"] as? [String: String] ?? [:]).filter { fm.fileExists(atPath: $0.value) }
                if !failed && outputPath == nil && stems.isEmpty { detail = "输出文件已移动或删除 · " + detail }
                return TaskItem(title: title, mode: mode, status: failed ? "失败" : "完成", detail: detail, rawError: raw, outputPath: outputPath, stems: stems)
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
        if let python = bundledPythonCore {
            env["SPP_PYTHON_CORE"] = python.path
            env["PATH"] = python.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        }
        return env
    }
    static func friendlyErrorMessage(_ raw: String) -> String {
        DiagnosticLogger.friendlyErrorMessage(raw)
    }

    private func runWorkerSync(_ arguments: [String]) throws -> [String: Any] {
        let command = arguments.first ?? "unknown"
        let install = command == "model-download" || command == "runtime-install"
        let logFile = install ? "install.log" : "worker.log"
        let context = install ? arguments.prefix(2).joined(separator: " ") : command
        var privateValues = zip(arguments, arguments.dropFirst()).compactMap { flag, value in
            ["--text", "--ref-text", "--name", "--note"].contains(flag) ? value : nil
        }
        if ["voice-clone", "voice-default", "voice-delete"].contains(command), arguments.count > 1 {
            privateValues.append(arguments[1])
        }
        func failure(_ text: String, exit: Int32? = nil) -> DiagnosticFailure {
            logger.failure(text, context: context, file: logFile, exit: exit, privateValues: privateValues)
        }
        guard let worker = workerURL else { throw failure("App 内缺少统一 Worker") }
        guard let python = bundledPythonCore, FileManager.default.isExecutableFile(atPath: python.path) else {
            throw failure("App 内缺少 Python Core")
        }

        logger.append(logFile, "worker start command=\(context)")
        let process = Process()
        process.executableURL = python
        process.arguments = [worker.path] + arguments
        process.environment = workerEnvironment()
        let result: (stdout: Data, stderr: String)
        do { result = try process.capture() }
        catch { throw failure("Worker 启动失败：\(error.localizedDescription)") }

        let output = String(decoding: result.stdout, as: UTF8.self)
        let last = output.split(whereSeparator: \.isNewline).last ?? ""
        let json = (try? JSONSerialization.jsonObject(with: Data(last.utf8))) as? [String: Any]
        let exit = process.terminationStatus
        // A progress event is not a final success response, even if it is valid JSON.
        guard exit == 0, let json, json["ok"] as? Bool == true else {
            var parts: [String] = []
            if let reason = json?["error"] as? String, !reason.isEmpty { parts.append(reason) }
            if !result.stderr.isEmpty && !parts.contains(result.stderr) { parts.append(result.stderr) }
            if parts.isEmpty {
                // Never dump arbitrary JSON: it can contain user voice libraries or transcripts.
                if json == nil, !last.isEmpty, !last.hasPrefix("{"), !last.hasPrefix("[") {
                    parts.append(String(last))
                } else {
                    parts.append("处理进程未返回有效结果（退出码 \(exit)）")
                }
            }
            throw failure(parts.joined(separator: "\n"), exit: exit)
        }
        logger.append(logFile, "worker done command=\(context) exit=0")
        return json
    }

    private func mutateTask(_ id: UUID, stems: [String: String] = [:], status: String, detail: String, rawError: String? = nil, output: String? = nil) {
        DispatchQueue.main.async {
            guard let index = self.tasks.firstIndex(where: { $0.id == id }) else { return }
            self.tasks[index].status = status
            self.tasks[index].detail = detail
            if let rawError { self.tasks[index].rawError = rawError }
            if let output { self.tasks[index].outputPath = output }
            self.tasks[index].stems = stems
            if status == "完成" || status == "失败" {
                let finished = self.tasks.remove(at: index)
                let next = self.tasks.firstIndex { $0.status != "等待中" && $0.status != "处理中" }
                self.tasks.insert(finished, at: next ?? self.tasks.endIndex)
            }
        }
    }
    private func enqueue(_ batch: [TaskItem]) {
        // Keep batches in the same FIFO order as taskExecutionQueue.
        let end = tasks.lastIndex { $0.status == "等待中" || $0.status == "处理中" }
        tasks.insert(contentsOf: batch, at: end.map { $0 + 1 } ?? 0)
    }

    func process(
        _ urls: [URL],
        mode: ToolMode,
        outputMode: String = "beside",
        customOutputDir: String = "",
        keep: String = "instrumental"
    ) {
        guard !urls.isEmpty else { return }
        let items: [(URL, TaskItem)] = urls.map { url in
            let item = TaskItem(title: url.lastPathComponent, mode: mode.rawValue, status: "等待中", detail: "", outputPath: nil)
            return (url, item)
        }
        enqueue(items.map { $0.1 })
        taskExecutionQueue.async {
            for (url, item) in items {
                let id = item.id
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
                    self.mutateTask(id, stems: output.stems, status: "完成", detail: "已完成", output: output.path)
                } catch {
                    let failure = error as? DiagnosticFailure ?? self.logger.failure(error.localizedDescription, context: "task \(mode.rawValue)")
                    let friendly = failure.summary
                    DispatchQueue.main.async { self.lastTaskSummary = summary + " · 失败" }
                    self.mutateTask(id, status: "失败", detail: friendly, rawError: failure.detail)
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
    ) throws -> (path: String, stems: [String: String]) {
        let targetDir = effectiveOutputDir(for: url, outputMode: outputMode, customOutputDir: customOutputDir)
        var audio = url.path
        if mode == .convert || (mode == .convertAndSeparate && url.pathExtension.lowercased() == "ncm") {
            guard url.pathExtension.lowercased() == "ncm" else {
                throw WorkerError.message("格式转换仅支持 NCM 文件")
            }
            let json = try runWorkerSync(["convert", audio, "--output-dir", targetDir])
            guard let path = json["output"] as? String else { throw WorkerError.message("未找到转换结果") }
            if mode == .convert { return (path, [:]) }
            audio = path
        }
        let json = try runWorkerSync(["separate", audio, "--output-dir", targetDir, "--keep", keep])
        var stems: [String: String] = [:]
        for key in ["instrumental", "vocals"] { stems[key] = json[key] as? String }
        guard let path = stems["instrumental"] ?? stems["vocals"] else { throw WorkerError.message("未找到分离结果") }
        return (path, stems)
    }

    var componentBusy: Bool { batchBusy || modelBusy != nil || runtimeBusy != nil }

    var canChangeComponents: Bool {
        !checking && modelsLoaded && coreReady && !componentBusy
    }

    var allComponentsReady: Bool {
        canChangeComponents && doctorOK && doctorChecks["asr_optional"] == true && missingComponents.isEmpty
    }

    var onlyWhisperMissing: Bool {
        doctorOK && (!whisperInstalled || !asrRuntimeInstalled)
            && qwenRuntimeInstalled && qwenInstalled && separatorInstalled && melInstalled
    }

    var canInstallMissing: Bool { canChangeComponents && !missingComponents.isEmpty }

    func refreshEnvironment() {
        guard !checking && !componentBusy else { return }
        if !modelsLoaded { modelStatusMessage = "" }
        checking = true
        modelsLoaded = false
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let doctor = try self.runWorkerSync(["doctor"])
                let json = try self.runWorkerSync(["model-status"])
                let models = json["models"] as? [String: Any] ?? [:]
                let runtime = json["runtime"] as? [String: Any] ?? [:]
                let whisper = models["whisper"] as? [String: Any] ?? [:]
                let asr = runtime["asr_python"] as? [String: Any] ?? [:]
                let qwen = models["qwen"] as? [String: Any] ?? [:]
                let mel = models["mel_deux"] as? [String: Any] ?? [:]
                let qrun = runtime["qwen_python"] as? [String: Any] ?? [:]
                let sep = runtime["separator"] as? [String: Any] ?? [:]
                guard let checks = doctor["checks"] as? [String: Bool],
                      let core = doctor["core_ready"] as? Bool, let ready = doctor["ready"] as? Bool,
                      [whisper, asr, qwen, mel, qrun, sep].allSatisfy({ $0["installed"] is Bool }) else {
                    throw self.logger.failure("环境检查结果不完整，请重新检查。", context: "doctor", file: "worker.log")
                }
                DispatchQueue.main.async {
                    self.doctorChecks = checks
                    self.coreReady = core
                    self.doctorOK = ready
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
                    self.modelsLoaded = true
                    self.checking = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.doctorChecks = ["worker": false]
                    self.coreReady = false
                    self.doctorOK = false
                    self.checking = false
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
        guard canChangeComponents else { return }
        modelBusy = "link"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let flag = kind == "qwen" ? "--qwen-model-dir" : (kind == "whisper" ? "--asr-model" : "--mel-model-dir")
                _ = try self.runWorkerSync(["model-link", flag, url.path])
                DispatchQueue.main.async {
                    self.modelBusy = nil
                    self.modelStatusMessage = "已链接本地模型"
                    self.refreshEnvironment()
                }
            } catch {
                DispatchQueue.main.async {
                    self.modelBusy = nil
                    self.modelStatusMessage = error.localizedDescription
                }
            }
        }
    }

    func downloadModel(_ kind: String) {
        guard canChangeComponents else { return }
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
                    self.refreshEnvironment()
                }
            } catch {
                DispatchQueue.main.async {
                    self.modelBusy = nil
                    self.modelStatusMessage = error.localizedDescription
                }
            }
        }
    }

    func installRuntime(_ kind: String) {
        guard canChangeComponents else { return }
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
                    self.refreshEnvironment()
                }
                self.logger.append("install.log", "runtime install completed kind=\(kind)")
            } catch {
                let message = self.logger.sanitize(error.localizedDescription)
                DispatchQueue.main.async {
                    self.runtimeBusy = nil
                    self.modelStatusMessage = message
                }
            }
        }
    }

    var missingComponents: [(String, String)] {
        var work: [(String, String)] = []
        if !qwenRuntimeInstalled { work.append(("runtime", "qwen")) }
        if !qwenInstalled { work.append(("model", "qwen")) }
        if !separatorInstalled { work.append(("runtime", "mel")) }
        if !melInstalled { work.append(("model", "mel")) }
        if !asrRuntimeInstalled { work.append(("runtime", "asr")) }
        if !whisperInstalled { work.append(("model", "whisper")) }
        return work
    }

    func installAllComponents() {
        guard canInstallMissing else { return }
        let work = missingComponents
        batchProgress = ""
        modelStatusMessage = ""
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
                        self.refreshEnvironment()
                    }
                    return
                }
            }
            DispatchQueue.main.async {
                self.batchBusy = false
                self.batchProgress = "模型与运行环境安装完成"
                self.refreshEnvironment()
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
    func saveVoice(name: String, ref: URL, refText: String, note: String, makeDefault: Bool, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var args = ["voice-save", "--name", name, "--ref-audio", ref.path]
            if !refText.isEmpty { args += ["--ref-text", refText] }
            if !note.isEmpty { args += ["--note", note] }
            if makeDefault { args.append("--default") }
            do {
                _ = try self.runWorkerSync(args)
                DispatchQueue.main.async { self.voiceStatus = "人声模板已保存"; completion(nil) }
                self.refreshVoices()
            } catch {
                DispatchQueue.main.async { completion(Self.friendlyErrorMessage(error.localizedDescription)) }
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

        guard !voiceBusy else { return }
        guard temporaryRef != nil || templateID != nil else {
            voiceStatus = "请选择参考音或人声模板"
            return
        }
        voiceBusy = true
        lastVoiceOutput = nil
        let title = String(script.prefix(18))
        let item = TaskItem(
            title: title.isEmpty ? "声音克隆" : title,
            mode: "声音克隆",
            status: "等待中",
            detail: "已加入生成队列",
            outputPath: nil
        )
        enqueue([item])
        voiceStatus = "已加入生成队列"
        let taskID = item.id
        let expandedOutput = NSString(string: outputDir).expandingTildeInPath

        taskExecutionQueue.async {
            self.mutateTask(taskID, status: "处理中", detail: "正在生成…")
            DispatchQueue.main.async {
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
                let failure = error as? DiagnosticFailure ?? self.logger.failure(error.localizedDescription, context: "task 声音克隆")
                let friendly = failure.summary
                self.mutateTask(taskID, status: "失败", detail: friendly, rawError: failure.detail)
                DispatchQueue.main.async {
                    self.voiceBusy = false
                    self.voiceStatus = friendly
                }
            }
        }
    }

    func togglePreview(_ path: String?) {
        guard let path, FileManager.default.fileExists(atPath: path) else {
            stopPreview()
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
            player.isMeteringEnabled = true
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
            previewStatus = "试听失败：" + logger.failure(error.localizedDescription, context: "preview").summary
        }
    }

    func previewLevel() -> Double {
        guard previewIsPlaying, let player = previewPlayer else { return 0 }
        player.updateMeters()
        let peak = (0..<player.numberOfChannels).map { player.averagePower(forChannel: $0) }.max() ?? -160
        return pow(10, Double(peak) / 20)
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
            guard self.previewPlayer === player else { return }
            self.previewPlayer = nil
            self.previewPath = nil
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
        let recent = ["app.log", "worker.log", "install.log", "resolve.log"].flatMap { file in
            logger.tail(file, lines: 8).map { "[\(file)] \($0)" }
        }.joined(separator: "\n")

        return """
        SPP Audio Studio Diagnostic Report
        Version: \(appVersion) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"))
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

        Whisper:
        Model: \(whisperInstalled ? "Installed" : "Missing")
        Runtime: \(asrRuntimeInstalled ? "Installed" : "Missing")
        Runtime Source: \(asrRuntimeSource)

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
        guard let path, FileManager.default.fileExists(atPath: path) else {
            previewStatus = "输出文件已移动或删除"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
