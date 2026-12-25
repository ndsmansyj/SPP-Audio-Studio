import SwiftUI
import UniformTypeIdentifiers

extension ToolMode {
    static let referenceFormats = ["mp3", "flac", "wav", "m4a", "aac", "aif", "aiff", "caf"]
    static let separationFormats = referenceFormats + ["ogg", "opus", "mp4", "mov", "ncm"]
    var extensions: [String] {
        switch self {
        case .convert: return ["ncm"]
        case .separate, .convertAndSeparate: return Self.separationFormats
        }
    }
    var hint: String {
        switch self {
        case .convert: return "NCM  →  原始 MP3 / FLAC"
        case .separate: return "支持常用音频、NCM 及 MP4 / MOV 音轨"
        case .convertAndSeparate: return "NCM 先转换再分离，普通音频直接分离"
        }
    }
    func accepts(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
}

func pickAudio(extensions: [String], multiple: Bool = false) -> [URL] {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = multiple
    panel.canChooseDirectories = false
    panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
    panel.prompt = "添加"
    return panel.runModal() == .OK ? panel.urls : []
}

final class FileDraft: ObservableObject {
    @Published var files: [URL] = []
    @Published var message = ""
    @Published var mode: ToolMode { didSet { message = "" } }
    init(mode: ToolMode) { self.mode = mode }
    var compatible: [URL] { files.filter(mode.accepts) }

    func add(_ urls: [URL]) {
        var seen = Set(files.map(\.path))
        var skipped = 0
        var duplicates = 0
        var added: [URL] = []
        for url in urls.map(\.standardizedFileURL) {
            guard url.isFileURL, mode.accepts(url),
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else {
                skipped += 1
                continue
            }
            if seen.insert(url.path).inserted { added.append(url) } else { duplicates += 1 }
        }
        files += added
        var notes: [String] = []
        if skipped > 0 { notes.append("跳过 \(skipped) 个不支持或无法读取的文件") }
        if duplicates > 0 { notes.append("忽略 \(duplicates) 个重复文件") }
        message = notes.joined(separator: " · ")
    }

    func submit(_ process: ([URL]) -> Void) {
        let batch = compatible
        guard !batch.isEmpty else { return }
        process(batch)
        files.removeAll(where: mode.accepts)
        message = "已加入队列 · \(batch.count) 个文件"
    }
}

struct FileWorkspace: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var draft: FileDraft
    let isWorkbench: Bool
    @AppStorage private var outputMode: String
    @AppStorage private var outputDir: String
    @AppStorage private var keep: String

    init(draft: FileDraft, key: String) {
        self.draft = draft
        isWorkbench = key == "workbench"
        _outputMode = AppStorage(wrappedValue: "beside", "\(key).outputMode")
        _outputDir = AppStorage(wrappedValue: "", "\(key).outputDir")
        _keep = AppStorage(wrappedValue: "instrumental", "\(key).keep")
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 15) {
                        Text("拖入文件或点击「选择文件」  ·  " + draft.mode.hint).font(AppUI.caption).foregroundStyle(AppUI.dim)
                        if isWorkbench {
                            ChoiceRow(
                                title: "处理模式",
                                value: Binding(
                                    get: { draft.mode.rawValue },
                                    set: {
                                        if let mode = ToolMode(rawValue: $0) { draft.mode = mode }
                                    }), options: ToolMode.allCases.map { ($0.rawValue, $0.rawValue) })
                        }
                        if draft.mode != .convert {
                            ChoiceRow(
                                title: "分离输出", value: $keep,
                                options: [("instrumental", "仅伴奏"), ("vocals", "仅人声"), ("both", "人声 + 伴奏")])
                        }
                        Destination(mode: $outputMode, directory: $outputDir)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 30).padding(.vertical, 24)
                    fileList.padding(.horizontal, 30).padding(.bottom, 16)
                }
            }
            Divider()
            controls
        }
    }

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Text("待处理").font(AppUI.sectionTitle)
                Text(String(format: "%02d", draft.files.count)).font(AppUI.mono).foregroundStyle(AppUI.dim)
                Spacer()
                if !draft.files.isEmpty {
                    Button("清空列表") {
                        draft.files.removeAll()
                        draft.message = ""
                    }.buttonStyle(StudioButton(kind: .quiet))
                }
            }.frame(height: 52)
            if draft.files.isEmpty {
                Text("可批量添加文件，处理结果将另存为新文件。").font(.system(size: 13)).foregroundStyle(AppUI.dim)
            }
            LazyVStack(spacing: 0) {
                ForEach(draft.files, id: \.path) { url in
                    HStack(spacing: 12) {
                        Image(systemName: "waveform")
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                        Spacer()
                        if !draft.mode.accepts(url) {
                            Text("当前模式跳过").foregroundStyle(AppUI.tone).font(AppUI.caption)
                        }
                        Text(url.pathExtension.uppercased()).font(AppUI.mono).foregroundStyle(AppUI.dim)
                        Button {
                            draft.files.removeAll { $0 == url }
                            draft.message = ""
                        } label: {
                            Image(systemName: "xmark").frame(width: 22)
                        }
                        .buttonStyle(StudioButton(kind: .quiet)).help("移出列表").accessibilityLabel(
                            "移除 \(url.lastPathComponent)")
                    }.frame(height: 40)
                    Divider()
                }
            }
        }
    }

    private var controls: some View {
        let count = draft.compatible.count
        let missingDir = outputMode == "custom" && outputDir.isEmpty
        let skipped = draft.files.count - count
        let note = missingDir ? "请先选择导出目录" : skipped > 0 ? "当前模式将跳过 \(skipped) 个文件" : draft.message
        return HStack {
            Text(note.isEmpty ? "仅处理你有权使用的音频" : note)
                .font(AppUI.caption).foregroundStyle(skipped > 0 || missingDir ? AppUI.tone : AppUI.dim)
                .lineLimit(2).help(note)
            Spacer()
            Button {
                draft.submit { batch in
                    state.process(
                        batch, mode: draft.mode, outputMode: outputMode, customOutputDir: outputDir, keep: keep)
                }
            } label: {
                Text(count > 0 ? "开始处理 · \(count)" : "开始处理")
                Image(systemName: "arrow.up.right")
            }.buttonStyle(StudioButton(kind: .dark, height: 40)).keyboardShortcut(.return, modifiers: .command)
                .disabled(count == 0 || missingDir).fixedSize().help("开始处理  ⌘↩")
        }.padding(.horizontal, 30).frame(height: 72)
    }
}
