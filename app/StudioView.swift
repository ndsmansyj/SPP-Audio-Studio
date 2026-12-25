import SwiftUI

#if !STUDIO_TESTS
    @main
#endif
struct SPPAudioStudioApp: App {
    @StateObject private var state = AppState()
    @StateObject private var updates = StudioUpdates()
    var body: some Scene {
        Window("SPP Audio Studio", id: "studio") {
            RootView()
                .environmentObject(state)
                .environmentObject(updates)
                .onAppear {
                    state.refreshEnvironment()
                    state.refreshVoices()
                }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { updates.check() }.disabled(!updates.available)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 790)
        .windowResizability(.contentMinSize)
    }
}

enum AppUI {
    static let paper = Color(red: 245 / 255, green: 244 / 255, blue: 239 / 255)
    static let ink = Color(white: 17 / 255)
    static let signal = Color(red: 1, green: 80 / 255, blue: 43 / 255)
    static let tone = Color(red: 180 / 255, green: 43 / 255, blue: 11 / 255)
    static let dim = Color(red: 101 / 255, green: 100 / 255, blue: 94 / 255)
    static let line = ink.opacity(0.17)
    static let sectionTitle = Font.system(size: 16, weight: .semibold)
    static let body = Font.system(size: 14)
    static let caption = Font.system(size: 12)
    static let mono = Font.custom("Menlo", size: 11)
    static let mark = Bundle.main.url(forResource: "IntervalMark", withExtension: "png").flatMap {
        NSImage(contentsOf: $0)
    }
}

struct StudioButton: ButtonStyle {
    enum Kind { case primary, dark, outline, quiet }
    var kind: Kind = .outline
    var height: CGFloat = 32
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hover || configuration.isPressed)
        let fill = kind == .primary ? AppUI.signal : kind == .dark ? AppUI.ink : Color.clear
        return HStack(spacing: 6) { configuration.label }
            .font(.system(size: height >= 38 ? 14 : 13, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, kind == .quiet ? 4 : height >= 38 ? 20 : 14)
            .frame(height: height)
            .foregroundStyle(
                kind == .dark && !active || kind == .primary && active
                    ? AppUI.paper : (kind == .quiet && active ? AppUI.tone : AppUI.ink)
            )
            .background(active && kind != .quiet ? (kind == .primary ? AppUI.ink : AppUI.signal) : fill, in: Capsule())
            .overlay {
                if kind == .outline {
                    RoundedRectangle(cornerRadius: height / 2, style: .circular).strokeBorder(
                        active ? AppUI.signal : AppUI.ink.opacity(0.38)
                    ).allowsHitTesting(false)
                }
            }
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.46)
            .onHover { hover = $0 }
    }
}

struct RootView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var updates: StudioUpdates
    @State var selection: StudioPage = .workbench
    @StateObject private var bench = FileDraft(mode: .convertAndSeparate)
    @StateObject private var convert = FileDraft(mode: .convert)
    @StateObject private var separate = FileDraft(mode: .separate)
    @StateObject private var voice = VoiceDraft()
    @State private var targeted = false
    @State private var showDiagnostics = false
    @StateObject private var resolve = ResolveModel()
    private var files: FileDraft {
        selection == .convert ? convert : (selection == .separate ? separate : bench)
    }

    var body: some View {
        VStack(spacing: 0) {
            masthead
            Rectangle().fill(AppUI.line).frame(height: 1)
            if selection == .resolve {
                ResolveWorkspace(m: resolve)
            } else {
                standardWorkspace
            }
            PreviewBar()
        }
        .frame(minWidth: 1000, minHeight: 610)
        .font(AppUI.body)
        .foregroundStyle(AppUI.ink)
        .background(AppUI.paper.ignoresSafeArea())
        .preferredColorScheme(.light)
        .tint(AppUI.tone)
        .buttonStyle(StudioButton())
        .onChange(of: selection) { previous, current in
            targeted = false
            if current == .resolve { state.stopPreview() }
            if previous == .resolve {
                resolve.stop()
                state.refreshVoices()
            }
        }
        .onAppear { updates.start(state: state, resolve: resolve) }
        .onOpenURL { url in
            guard let page = StudioPage(url: url), NSApp.mainWindow?.attachedSheet == nil else { return }
            if selection == page { resolve.send("refresh", silent: true) }
            selection = page
        }
    }

    private var standardWorkspace: some View {
        StudioColumns {
            VStack(spacing: 0) {
                StudioHeader(page: selection, targeted: targeted) { action }
                Divider().padding(.horizontal, 30)
                Group {
                    switch selection {
                    case .workbench: FileWorkspace(draft: bench, key: "workbench")
                    case .convert: FileWorkspace(draft: convert, key: "convert")
                    case .separate: FileWorkspace(draft: separate, key: "separate")
                    case .clone: VoiceCloneView(draft: voice)
                    case .environment: EnvironmentView().padding(.horizontal, 30)
                    case .resolve: EmptyView()
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                guard selection.acceptsFiles, !urls.isEmpty else { return false }
                files.add(urls)
                return true
            } isTargeted: {
                targeted = selection.acceptsFiles && $0
            }
            .overlay {
                if targeted { Rectangle().strokeBorder(AppUI.signal, lineWidth: 2).allowsHitTesting(false) }
            }
        } sidebar: {
            QueueView(page: selection)
        }
    }

    @ViewBuilder private var action: some View {
        switch selection {
        case .clone:
            Button {
                voice.showAdd = true
            } label: {
                Label("新建人声模板", systemImage: "plus")
            }
        case .environment:
            Button {
                state.refreshEnvironment()
            } label: {
                Label(state.checking ? "检查中…" : "重新检查", systemImage: "arrow.clockwise")
            }.disabled(state.checking || state.componentBusy)
        case .resolve: EmptyView()
        case .workbench, .convert, .separate:
            Button {
                files.add(pickAudio(extensions: files.mode.extensions, multiple: true))
            } label: {
                Label(files.files.isEmpty ? "选择文件" : "继续添加", systemImage: "plus")
            }.keyboardShortcut("o").help("选择文件  ⌘O")
        }
    }

    private var masthead: some View {
        HStack(spacing: 0) {
            if let mark = AppUI.mark {
                Image(nsImage: mark).resizable().scaledToFit().frame(width: 136).accessibilityLabel("101interval")
            } else {
                Text("101interval").bold()
            }
            ViewThatFits(in: .horizontal) {
                Text("SPP Audio Studio").fixedSize()
                Text("Studio").fixedSize()
                Color.clear.frame(width: 0, height: 1)
            }.font(.custom("HelveticaNeue-Medium", size: 15)).padding(.leading, 16).layoutPriority(-1)
            Spacer(minLength: 12)
            ForEach(Array(StudioPage.allCases.enumerated()), id: \.element) { i, item in
                Button {
                    selection = item
                } label: {
                    Text(item.rawValue).fixedSize()
                }
                .buttonStyle(StudioButton(kind: selection == item ? .dark : .quiet, height: 34))
                .frame(width: item == .environment ? 104 : item == .workbench ? 76 : 88)
                .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                .help("\(item.rawValue)  ⌘\(i+1)")
                .accessibilityAddTraits(selection == item ? .isSelected : [])
                if item == .resolve { ResolveHelp() }
            }
            Spacer(minLength: 12)
            Button {
                showDiagnostics = true
            } label: {
                Circle().fill(state.checking ? AppUI.dim : AppUI.signal).frame(width: 8, height: 8)
                Text("引擎与诊断").fixedSize()
            }
            .buttonStyle(StudioButton(kind: .quiet))
            .help("检查本机引擎、复制诊断报告或打开日志")
            .sheet(isPresented: $showDiagnostics) {
                EngineDiagnostics()
            }
        }
        .padding(.horizontal, 28).frame(height: 60)
    }
}

private struct ResolveHelp: View {
    @State private var showing = false
    private let guide = """
    1. 首次点击「达芬奇」或按 ⌘6，自动安装脚本。
    2. 在 DaVinci Resolve Studio 的「偏好设置 → 系统 → 常规」中，将「外部脚本」设为「本地」。
    3. 打开工程和时间线，从「工作区 → 脚本 → Resolve Tools」进入。没看到菜单时，重启达芬奇。
    4. 选取参考音，写入新文案，生成后试听或拖到时间线。
    """

    var body: some View {
        Button { showing = true } label: {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(showing ? AppUI.tone : AppUI.dim)
                .frame(width: 26, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, -8)
        .accessibilityLabel("达芬奇使用说明")
        .accessibilityHint(guide)
        .onHover { showing = $0 }
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("达芬奇配音").font(AppUI.sectionTitle)
                Text(guide).font(.system(size: 13)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(AppUI.ink).padding(18).frame(width: 334).background(AppUI.paper)
        }
    }
}

struct ChoiceRow: View {
    let title: String
    @Binding var value: String
    let options: [(String, String)]
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 14, weight: .medium)).frame(width: 82, alignment: .leading)
            ForEach(options, id: \.0) { option in
                Button(option.1) { value = option.0 }
                    .buttonStyle(StudioButton(kind: value == option.0 ? .dark : .outline))
                    .accessibilityAddTraits(value == option.0 ? .isSelected : [])
            }
        }.accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

struct Destination: View {
    @Binding var mode: String
    @Binding var directory: String
    var options = [("beside", "源文件旁边")]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChoiceRow(title: "导出位置", value: $mode, options: options + [("custom", "自定义目录")])
            if mode == "custom" {
                HStack {
                    Text(directory.isEmpty ? "请先选择导出目录" : directory).font(AppUI.caption).lineLimit(1).truncationMode(
                        .middle
                    ).help(directory)
                    Button("选择目录…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.prompt = "选择"
                        if panel.runModal() == .OK, let url = panel.url { directory = url.path }
                    }.fixedSize()
                }.padding(.leading, 90)
            }
        }
    }
}


/// The project library needs room for draggable waveforms and batch controls.
struct StudioColumns<Content: View, Sidebar: View>: View {
    var projectLibrary = false
    @ViewBuilder let content: () -> Content
    @ViewBuilder let sidebar: () -> Sidebar

    var body: some View {
        GeometryReader { bounds in
            let width = projectLibrary
                ? min(584, max(414, bounds.size.width * 0.40))
                : min(356, max(296, bounds.size.width * 0.29))
            HStack(spacing: 0) {
                content().frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(AppUI.line).frame(width: 1)
                sidebar().frame(width: width)
            }
        }
    }
}
