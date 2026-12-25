import SwiftUI
import UniformTypeIdentifiers

struct EnvironmentView: View {
    @EnvironmentObject var state: AppState

    @State private var pendingDownload: DownloadRequest?

    private struct DownloadRequest: Identifiable {
        let id: String
        let title: String
        let size: String
        let managed: Bool
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                setupSummary
                UpdatePanel()

                if !state.modelStatusMessage.isEmpty {
                    Text(state.modelStatusMessage).font(AppUI.caption).foregroundStyle(AppUI.tone).textSelection(
                        .enabled)
                }

                VStack(alignment: .leading, spacing: 20) {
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

                AgentAccess()

                DiagnosticActions()

                DisclosureGroup("环境详细检查") {
                    EngineChecks().padding(.top, 10)
                }

                Text("说明：模型下载到 App 自己的 Models 目录；可在模型卡片展开手动下载说明。只接受符合固定大小与 SHA-256 的文件；“链接本地”仅记录路径，不移动原模型。")
                    .font(AppUI.caption)
                    .foregroundStyle(.secondary)
            }.padding(.vertical, 20)
        }
        .onAppear { state.refreshEnvironment() }
        .alert(item: $pendingDownload) { request in
            Alert(
                title: Text(request.managed ? "重新校验 \(request.title)？" : "另存 \(request.title) 到 App？"),
                message: Text(request.managed
                    ? "将校验 App 内的模型，仅下载缺失或损坏的文件。"
                    : "本机模型已经可用。继续会在 App 的模型目录另存一份（\(request.size)），原文件保留。"),
                primaryButton: .cancel(Text("取消")),
                secondaryButton: .default(Text(request.managed ? "校验并补齐" : "继续下载")) {
                    state.downloadModel(request.id)
                }
            )
        }
    }

    private var setupSummary: some View {
        HStack(spacing: 12) {
            if state.checking || state.componentBusy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: state.allComponentsReady ? "checkmark.seal.fill" : "info.circle")
                    .font(.title2)
            }
            VStack(alignment: .leading, spacing: 4) {
                if state.checking {
                    Text("正在检查本机环境…")
                } else if state.componentBusy {
                    Text(state.batchBusy ? "正在安装组件…" : "正在更新组件…")
                } else if state.allComponentsReady {
                    Text("一切就绪")
                    Text("3 个模型和 3 套运行环境均可用，无需下载。")
                        .font(AppUI.caption).foregroundStyle(.secondary)
                } else if state.canInstallMissing {
                    Text(state.onlyWhisperMissing ? "可选装 Whisper 自动转写" : "缺少 \(state.missingComponents.count) 个组件")
                    Text("只安装缺少的组件，已安装和已链接的会跳过。")
                        .font(AppUI.caption).foregroundStyle(.secondary)
                } else {
                    Text(state.modelsLoaded ? "请在「引擎与诊断」查看异常项" : "无法确认组件状态，请重新检查")
                }
                if !state.batchProgress.isEmpty && !state.allComponentsReady && !state.checking {
                    Text(state.batchProgress).font(AppUI.caption).foregroundStyle(.secondary)
                        .lineLimit(3).textSelection(.enabled)
                }
            }
            .font(AppUI.sectionTitle)
            Spacer(minLength: 8)
            if state.canInstallMissing {
                Button(state.onlyWhisperMissing ? "安装 Whisper" : "一键补齐") {
                    state.installAllComponents()
                }.buttonStyle(StudioButton(kind: .dark))
            }
            Picker(
                "下载源",
                selection: Binding(
                    get: { state.downloadSource },
                    set: { state.setDownloadSource($0) }
                )
            ) {
                Text("自动选择").tag("auto")
                Text("镜像优先").tag("mirror")
                Text("官方优先").tag("official")
            }
            .pickerStyle(.menu)
            .frame(width: 190)
            .help("自动模式优先使用 ModelScope")
            .disabled(!state.canChangeComponents)
        }
        .padding(16)
        .background(AppUI.ink.opacity(0.055))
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
                    if installed {
                        pendingDownload = DownloadRequest(id: kind, title: title, size: size, managed: source == "managed")
                    } else {
                        state.downloadModel(kind)
                    }
                } label: {
                    if state.modelBusy == kind {
                        ProgressView().controlSize(.small)
                        Text("下载中…")
                    } else {
                        Text(installed ? (source == "managed" ? "校验并补齐…" : "下载到 App…") : "下载到 App")
                    }
                }
                .buttonStyle(StudioButton(kind: installed ? .outline : .dark))
                .disabled(!state.canChangeComponents)

                Button("链接本地…") { chooseModelFolder(kind: kind) }
                    .disabled(!state.canChangeComponents)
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
                    .buttonStyle(StudioButton())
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
                .background(AppUI.signal.opacity(0.08))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(Rectangle().strokeBorder(AppUI.line))
    }

    private var runtimeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("推理运行环境").font(AppUI.sectionTitle)
                Spacer()
                Text(runtimeSummary)
                    .font(AppUI.caption)
                    .foregroundStyle((state.qwenRuntimeInstalled && state.separatorInstalled) ? AppUI.ink : AppUI.tone)
            }

            Text("App 自带 Python Core，不需要 Xcode Command Line Tools。Qwen / Mel 的推理依赖可以在这里一次安装，安装完成后离线使用。")
                .font(AppUI.caption)
                .foregroundStyle(.secondary)

            HStack {
                Label(
                    "Qwen / MLX：\(sourceLabel(state.qwenRuntimeSource))",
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
                    .buttonStyle(StudioButton(kind: .dark))
                    .disabled(!state.canChangeComponents)
                }
            }

            HStack {
                Label(
                    "Mel Separator：\(sourceLabel(state.separatorSource))",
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
                    .buttonStyle(StudioButton(kind: .dark))
                    .disabled(!state.canChangeComponents)
                }
            }

            HStack {
                Label(
                    "Whisper ASR（可选）：\(sourceLabel(state.asrRuntimeSource))",
                    systemImage: state.asrRuntimeInstalled ? "checkmark.circle.fill" : "xmark.circle")
                Spacer()
                if !state.asrRuntimeInstalled {
                    Button {
                        state.installRuntime("asr")
                    } label: {
                        if state.runtimeBusy == "asr" {
                            ProgressView().controlSize(.small)
                            Text("安装中…")
                        } else {
                            Text("安装 Whisper Runtime")
                        }
                    }
                    .buttonStyle(StudioButton(kind: .dark))
                    .disabled(!state.canChangeComponents)
                }
            }

            Text("运行环境安装会使用 App 内置 Python 和预编译包，不要求用户安装 Homebrew、Xcode 或系统 Python。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .overlay(Rectangle().strokeBorder(AppUI.line))
    }

    private var runtimeSummary: String {
        (state.qwenRuntimeInstalled && state.separatorInstalled) ? "已就绪" : "需要安装"
    }

    private func statusPill(installed: Bool, source: String) -> some View {
        Text(!state.modelsLoaded ? (state.checking ? "检查中…" : "状态未知") : (installed ? sourceLabel(source) : "未安装"))
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(AppUI.ink.opacity(0.05), in: Capsule())
            .foregroundStyle(installed ? AppUI.ink : AppUI.tone)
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
        let folder =
            kind == "qwen"
            ? "Qwen3-TTS-12Hz-1.7B-Base-8bit"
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
                "vocab.json",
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
        switch kind {
        case "qwen": panel.message = "选择 Qwen3-TTS-12Hz-1.7B-Base-8bit 模型目录"
        case "whisper": panel.message = "选择包含 config.json 和权重文件的 Whisper 模型目录"
        default: panel.message = "选择包含 becruily_deux.ckpt 的 Mel-Deux 模型目录"
        }
        if panel.runModal() == .OK, let url = panel.url {
            state.linkModel(kind: kind, url: url)
        }
    }
}

struct EngineDiagnostics: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Text("引擎与诊断").font(.title2.bold())
                if state.allComponentsReady {
                    Label("一切就绪", systemImage: "checkmark.seal.fill").font(AppUI.caption)
                }
                Spacer()
                Button(state.checking ? "检查中…" : "重新检查") { state.refreshEnvironment() }
                    .disabled(state.checking || state.componentBusy)
                Button("完成") { dismiss() }
                    .buttonStyle(StudioButton(kind: .dark))
                    .keyboardShortcut(.cancelAction)
            }
            EngineChecks()
            DiagnosticActions()
        }
        .padding(24)
        .frame(width: 700)
        .font(AppUI.body)
        .foregroundStyle(AppUI.ink)
        .background(AppUI.paper)
        .buttonStyle(StudioButton())
        .onAppear { state.refreshEnvironment() }
    }
}

private struct DiagnosticActions: View {
    @EnvironmentObject var state: AppState

    var body: some View {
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
            if !state.lastError.isEmpty {
                Text("最近错误 · " + state.lastError)
                    .font(AppUI.caption).foregroundStyle(AppUI.tone)
                    .lineLimit(2).textSelection(.enabled).help(state.lastError)
            }
            Text("复制前会隐藏本机路径、配音文案和常见凭据。分享前请检查报告内容。")
                .font(AppUI.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("复制诊断报告") { state.copyDiagnosticReport() }
                    .buttonStyle(StudioButton(kind: .dark))
                Button("复制最近错误") { state.copyLastError() }
                    .disabled(state.lastError.isEmpty)
                Button("打开日志文件夹") { state.openLogFolder() }
            }
        }
        .padding(16)
        .overlay(Rectangle().strokeBorder(AppUI.line))
    }
}

private struct EngineChecks: View {
    @EnvironmentObject var state: AppState

    private let labels: [String: String] = [
        "worker": "环境检查服务",
        "bundled_python_core": "App 内置 Python Core",
        "format_converter_binary": "本地格式转换器",
        "qwen_runtime": "Qwen / MLX Runtime",
        "qwen_model": "Qwen3-TTS 模型",
        "qwen_bridge": "Qwen 桥接层",
        "mel_runtime": "Mel Separator Runtime",
        "mel_model": "Mel-Deux 模型",
        "mel_config": "Mel-Deux 配置",
        "mel_ffmpeg": "Mel-Deux FFmpeg",
        "asr_optional": "Whisper 自动转写（可选）",
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 245), spacing: 12)], spacing: 12) {
            ForEach(state.doctorChecks.keys.sorted(), id: \.self) { key in
                let ok = state.doctorChecks[key] ?? false
                HStack {
                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(ok ? AppUI.ink : .red)
                    Text(labels[key] ?? key)
                    Spacer()
                    Text(ok ? "已就绪" : "缺失")
                        .font(AppUI.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .overlay(Rectangle().strokeBorder(AppUI.line))
            }
        }
    }
}

enum AgentSkill {
    static func install(source: URL, destination: URL) throws -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.appendingPathComponent("SKILL.md").path) else {
            return "未找到内置 Skill，请检查应用是否完整。"
        }
        if let path = try? fm.destinationOfSymbolicLink(atPath: destination.path) {
            return path == source.path ? "已启用。新建会话即可使用。" : "已保留同名链接，请检查 " + destination.path
        }
        guard !fm.fileExists(atPath: destination.path) else {
            return "已保留同名文件，请检查 " + destination.path
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: source.path)
        return "已启用。请在 Agent 中新建会话。"
    }
}

private struct AgentAccess: View {
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Agent 接入").font(AppUI.sectionTitle)
            Text("将内置 Skill 链接到当前用户的技能目录。仅在本机调用，不启动网络服务。")
                .font(AppUI.caption).foregroundStyle(.secondary)
            HStack {
                Button("启用 Codex") { enable(".agents") }
                Button("启用 Claude Code") { enable(".claude") }
                Button("复制检查命令") {
                    guard let path = Bundle.main.resourceURL?.appendingPathComponent("bin/spp").path else { return }
                    let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(quoted + " capabilities", forType: .string)
                    message = "已复制功能检查命令。"
                }
            }
            if !message.isEmpty {
                Text(message).font(AppUI.caption).textSelection(.enabled)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).overlay(Rectangle().strokeBorder(AppUI.line))
    }

    private func enable(_ folder: String) {
        guard let resources = Bundle.main.resourceURL else { return }
        let app = Bundle.main.bundleURL
        guard app.path.hasPrefix("/Applications/") || app.path.hasPrefix(NSHomeDirectory() + "/Applications/") else {
            message = "请先将应用拖入「应用程序」，再启用 Skill。"
            return
        }
        let dest = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(folder + "/skills/spp-audio-studio")
        do {
            message = try AgentSkill.install(source: resources.appendingPathComponent("agent/spp-audio-studio"),
                                             destination: dest)
        } catch { message = error.localizedDescription }
    }
}
