import SwiftUI

final class VoiceDraft: ObservableObject {
    @Published var selectedID: String?
    @Published var reference: URL?
    @Published var transcript = ""
    @Published var text = ""
    @Published var showAdd = false
}

private func chooseReference() -> URL? {
    pickAudio(extensions: ToolMode.referenceFormats).first
}

struct VoiceCloneView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var draft: VoiceDraft
    @State private var pendingDelete: VoiceTemplate?
    @AppStorage("clone.outputMode") private var outputMode = "default"
    @AppStorage("clone.outputDir") private var outputDir = ""

    private var template: VoiceTemplate? {
        guard draft.reference == nil else { return nil }
        return state.voices.first { $0.id == draft.selectedID } ?? state.voices.first { $0.isDefault }
            ?? state.voices.first
    }
    private var path: String? { draft.reference?.path ?? template?.referenceAudioPath }
    private var output: String {
        if outputMode == "custom" { return outputDir }
        if outputMode == "reference", let url = draft.reference { return url.deletingLastPathComponent().path }
        return ""
    }
    private var issue: String? {
        guard let path, FileManager.default.fileExists(atPath: path) else { return "请选择可用的参考音" }
        if (draft.reference == nil ? template?.referenceText ?? "" : draft.transcript).trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty,
            !(state.whisperInstalled && state.asrRuntimeInstalled)
        {
            return draft.reference == nil ? "模板缺少原话，请安装 Whisper 或更换参考音" : "请填写参考音原话，或安装 Whisper"
        }
        if draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请输入生成文案" }
        if outputMode == "custom" && outputDir.isEmpty { return "请选择导出目录" }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("参考声音").font(AppUI.sectionTitle)
                            Spacer()
                            RecordReferenceButton { url, text in
                                draft.reference = url
                                draft.transcript = text
                                if outputMode == "reference" { outputMode = "default" }
                            }.buttonStyle(StudioButton(kind: .dark))
                            Button("选择文件…") {
                                if let url = chooseReference() {
                                    stopReference()
                                    if draft.reference != url { draft.transcript = "" }
                                    draft.reference = url
                                }
                            }
                        }
                        referenceControls
                        Text("建议使用 5–15 秒清晰单人录音，仅使用已获授权的声音。安装 Whisper 后可留空原话，自动转写。")
                            .font(AppUI.caption).foregroundStyle(AppUI.dim)
                        Divider()
                        HStack {
                            Text("生成文案").font(AppUI.sectionTitle)
                            Spacer()
                            if draft.text.isEmpty {
                                Button("填入示例") {
                                    draft.text =
                                        "你好，欢迎试听。这是一段 SPP Audio Studio 的声音克隆测试。如果你能自然地听到这句话，说明人声模板、模型和本地推理都已经正常工作。"
                                }
                                .buttonStyle(StudioButton(kind: .quiet, height: 24))
                            }
                            Text("\(draft.text.count) 字").font(AppUI.caption).monospacedDigit().foregroundStyle(
                                AppUI.dim)
                        }
                        TextEditor(text: $draft.text).font(.system(size: 16)).lineSpacing(4)
                            .scrollContentBackground(.hidden).frame(minHeight: 128)
                            .overlay(alignment: .topLeading) {
                                if draft.text.isEmpty {
                                    Text("输入需要朗读的文字…").font(.system(size: 16)).foregroundStyle(AppUI.dim).padding(
                                        .leading, 5
                                    ).allowsHitTesting(false)
                                }
                            }
                            .padding(12).background(Color.white.opacity(0.55)).overlay(
                                Rectangle().strokeBorder(AppUI.line)
                            )
                            .accessibilityLabel("生成文案")
                        Destination(
                            mode: $outputMode, directory: $outputDir,
                            options: draft.reference == nil
                                ? [("default", "默认目录")] : [("default", "默认目录"), ("reference", "参考音旁边")])
                    }.padding(.horizontal, 30).padding(.vertical, 20)
                }
            }
            Divider()
            HStack {
                Text(state.voiceBusy ? state.voiceStatus : issue ?? state.voiceStatus).font(AppUI.caption).lineLimit(2)
                    .help(state.voiceStatus)
                Spacer()
                if let last = state.lastVoiceOutput {
                    Button(state.previewPath == last && state.previewIsPlaying ? "暂停" : "试听结果") {
                        state.togglePreview(last)
                    }
                    Button {
                        state.reveal(last)
                    } label: {
                        Image(systemName: "folder")
                    }.help("在 Finder 中显示")
                }
                Button(state.voiceBusy ? "生成中…" : "生成语音 ↗") {
                    state.clone(
                        templateID: template?.id, temporaryRef: draft.reference, temporaryRefText: draft.transcript,
                        text: draft.text, outputDir: output)
                }.buttonStyle(StudioButton(kind: .dark, height: 40)).keyboardShortcut(.return, modifiers: .command)
                    .disabled(state.voiceBusy || issue != nil).fixedSize()
            }.padding(.horizontal, 28).frame(height: 72)
        }
        .onAppear {
            state.refreshVoices()
            if draft.reference == nil && outputMode == "reference" { outputMode = "default" }
        }
        .sheet(isPresented: $draft.showAdd) {
            AddVoiceSheet(reference: draft.reference, original: draft.transcript).environmentObject(state)
        }
        .confirmationDialog(
            "删除人声模板？", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { voice in
            Button("删除「\(voice.name)」", role: .destructive) {
                stopReference()
                state.deleteVoice(voice.id)
                draft.selectedID = nil
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("只删除模板副本，原始参考音频会保留。")
        }
    }

    private func stopReference() {
        if let path, state.previewPath == path { state.stopPreview() }
    }

    @ViewBuilder private var referenceControls: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(state.voices) { voice in
                    Button(voice.name + (voice.isDefault ? "  ·  默认" : "")) {
                        stopReference()
                        draft.reference = nil
                        draft.selectedID = voice.id
                        if outputMode == "reference" { outputMode = "default" }
                    }
                }
            } label: {
                HStack {
                    Text(draft.reference?.lastPathComponent ?? template?.name ?? "选择模板").lineLimit(1).truncationMode(
                        .middle)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption)
                }
            }.frame(maxWidth: 235, alignment: .leading).controlSize(.large).disabled(state.voices.isEmpty)
            if let path {
                let playing = state.previewIsPlaying && state.previewPath == path
                Button {
                    state.togglePreview(path)
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.caption)
                    Text(playing ? "暂停" : "试听")
                }
            }
            Spacer()
            if let voice = template {
                if voice.isDefault {
                    Label("默认", systemImage: "pin.fill").font(AppUI.caption)
                } else {
                    Button("设为默认") { state.setDefaultVoice(voice.id) }.buttonStyle(StudioButton(kind: .quiet))
                }
                if !voice.isBundled {
                    Button {
                        pendingDelete = voice
                    } label: {
                        Image(systemName: "trash")
                    }.help("删除模板")
                        .buttonStyle(StudioButton(kind: .quiet)).disabled(state.voiceBusy)
                }
            } else if let ref = draft.reference {
                Button {
                    state.reveal(ref.path)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(StudioButton(kind: .quiet)).help("在 Finder 中显示参考音")
                Button("移除") {
                    stopReference()
                    draft.reference = nil
                    draft.transcript = ""
                    if outputMode == "reference" { outputMode = "default" }
                }
            }
        }
        if draft.reference != nil {
            TextField("临时参考音里的原话", text: $draft.transcript, axis: .vertical).lineLimit(2...5).textFieldStyle(.plain)
                .padding(10).overlay(Rectangle().strokeBorder(AppUI.line))
        } else if let voice = template {
            if !voice.note.isEmpty { Text(voice.note).font(AppUI.caption) }
            if !voice.referenceText.isEmpty {
                Text(voice.referenceText).font(AppUI.caption).lineLimit(2).help(voice.referenceText).textSelection(
                    .enabled)
            }
        }
    }
}

struct AddVoiceSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var transcript = ""
    @State private var note = ""
    @State private var ref: URL?
    @State private var makeDefault = false
    @State private var saving = false
    @State private var error = ""
    init(reference: URL? = nil, original: String = "") {
        _ref = State(initialValue: reference)
        _transcript = State(initialValue: reference == nil ? "" : original)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("新建人声模板").font(.title2.bold())
            TextField("模板名称", text: $name)
            HStack {
                Text(ref?.lastPathComponent ?? "WAV / M4A / MP3 / FLAC / AAC / AIFF / CAF").font(AppUI.caption)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if let ref {
                    Button(state.previewPath == ref.path && state.previewIsPlaying ? "暂停" : "试听") {
                        state.togglePreview(ref.path)
                    }
                }
                RecordReferenceButton { url, text in
                    ref = url
                    transcript = text
                    error = ""
                }
                Button("选择参考音…") {
                    if let file = chooseReference() {
                        if state.previewPath == ref?.path { state.stopPreview() }
                        if ref != nil && ref != file { transcript = "" }
                        ref = file
                    }
                }
            }
            TextField("参考音频里的原话", text: $transcript, axis: .vertical).lineLimit(2...5)
            Text(state.whisperInstalled && state.asrRuntimeInstalled ? "留空可在生成时自动转写。" : "未安装 Whisper，请填写参考音里的原话。").font(
                AppUI.caption)
            TextField("备注（可选）", text: $note)
            Toggle("设为默认人声", isOn: $makeDefault)
            if !error.isEmpty {
                Text(error).font(AppUI.caption).foregroundStyle(AppUI.tone).lineLimit(4).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? "保存中…" : "保存模板") {
                    guard let ref else { return }
                    saving = true
                    error = ""
                    state.saveVoice(
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines), ref: ref,
                        refText: transcript.trimmingCharacters(in: .whitespacesAndNewlines), note: note,
                        makeDefault: makeDefault
                    ) { failure in
                        saving = false
                        if let failure { error = failure } else { dismiss() }
                    }
                }.buttonStyle(StudioButton(kind: .dark)).keyboardShortcut(.defaultAction)
                    .disabled(
                        ref == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && !(state.whisperInstalled && state.asrRuntimeInstalled))
                    )
            }
        }.padding(26).frame(width: 530).controlSize(.large).background(AppUI.paper).disabled(saving)
            .onDisappear { if let ref, state.previewPath == ref.path { state.stopPreview() } }
            .interactiveDismissDisabled(saving)
    }
}
