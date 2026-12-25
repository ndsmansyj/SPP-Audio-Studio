import SwiftUI

struct QueueView: View {
    @EnvironmentObject var state: AppState
    let page: StudioPage
    @State private var filter = "全部"
    @State private var copiedID: UUID?

    private var tasks: [TaskItem] {
        state.tasks.filter { task in
            switch page {
            case .workbench: return true
            case .convert: return task.mode == ToolMode.convert.rawValue
            case .separate: return task.mode == ToolMode.separate.rawValue
            case .clone: return task.mode == "声音克隆"
            case .environment, .resolve: return true
            }
        }
    }

    var body: some View {
        let all = tasks
        let running = all.filter { $0.status == "处理中" }
        let waiting = all.filter { $0.status == "等待中" }
        let history = all.filter { $0.status == "完成" || $0.status == "失败" }
        let visible =
            filter == "全部"
            ? running + waiting + history : filter == "进行中" ? running + waiting : history.filter { $0.status == filter }
        VStack(spacing: 0) {
            HStack {
                Text("任务队列").font(.system(size: 20, weight: .semibold))
                Text(String(format: "%02d", visible.count)).font(AppUI.mono).foregroundStyle(AppUI.dim)
                Spacer()
                Menu(filter) {
                    ForEach(["全部", "进行中", "完成", "失败"], id: \.self) { value in
                        Button(value) { filter = value }
                    }
                }.menuStyle(.borderlessButton).fixedSize().help("按任务状态筛选")
            }.frame(height: 72)
            Divider()
            if visible.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 26, weight: .light)).foregroundStyle(AppUI.dim).accessibilityHidden(true)
                    Text(filter == "全部" ? "暂无任务" : "没有匹配的任务").font(AppUI.body)
                    if filter != "全部" { Button("显示全部") { filter = "全部" } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { task in
                            row(task).padding(.vertical, 14)
                            Divider()
                        }
                    }
                }.id(filter + page.rawValue)
            }
            Divider()
            HStack {
                Text("处理中 \(running.count)   /   等待 \(waiting.count)   /   历史 \(history.count)")
                    .font(AppUI.caption).monospacedDigit().foregroundStyle(AppUI.dim)
                Spacer()
            }.frame(height: 72)
        }
        .padding(.horizontal, 22)
        .onChange(of: page) { filter = "全部" }
        .onChange(of: all.count) { if !waiting.isEmpty || !running.isEmpty { filter = "全部" } }
    }

    private func row(_ task: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(task.title).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle).help(
                    task.title)
                Spacer()
                Text(task.status).font(AppUI.caption).fixedSize().foregroundStyle(
                    task.status == "失败" || task.status == "处理中" ? AppUI.tone : AppUI.dim)
            }
            if !task.detail.isEmpty && task.detail != "已完成" {
                Text(task.detail).font(AppUI.caption).foregroundStyle(AppUI.dim).lineLimit(2).help(task.detail)
            }
            HStack(spacing: 6) {
                Text(task.mode).font(AppUI.caption).foregroundStyle(AppUI.dim)
                Spacer(minLength: 0)
                if task.status == "失败" {
                    Button(copiedID == task.id ? "已复制" : "复制错误") {
                        state.copyErrorText(task.rawError ?? task.detail)
                        copiedID = task.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            if copiedID == task.id { copiedID = nil }
                        }
                    }
                }
                ForEach(task.outputs, id: \.path) { output in
                    let playing = state.previewPath == output.path && state.previewIsPlaying
                    Button {
                        state.togglePreview(output.path)
                    } label: {
                        Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 10))
                        Text(playing && output.label == "试听" ? "暂停" : output.label)
                    }
                    .help((playing ? "暂停 " : "试听 ") + URL(fileURLWithPath: output.path).lastPathComponent)
                    .contextMenu { Button("在 Finder 中显示") { state.reveal(output.path) } }
                }
                if let first = task.outputs.first {
                    Button {
                        state.reveal(task.outputs.first { $0.path == state.previewPath }?.path ?? first.path)
                    } label: {
                        Image(systemName: "folder")
                    }.help("在 Finder 中显示")
                }
            }.buttonStyle(StudioButton(kind: .quiet, height: 25))
        }
    }
}

struct PreviewBar: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if !state.previewStatus.isEmpty {
            HStack {
                if let path = state.previewPath {
                    Button {
                        state.togglePreview(path)
                    } label: {
                        Image(systemName: state.previewIsPlaying ? "pause.fill" : "play.fill").frame(width: 24)
                    }.help(state.previewIsPlaying ? "暂停" : "继续播放")
                    Text(URL(fileURLWithPath: path).lastPathComponent).lineLimit(1).truncationMode(.middle)
                }
                Text(state.previewStatus).font(AppUI.caption).lineLimit(2).help(state.previewStatus)
                Spacer()
                Button {
                    state.stopPreview()
                } label: {
                    Image(systemName: "xmark").frame(width: 24)
                }.help("停止并关闭试听")
            }.buttonStyle(StudioButton(kind: .quiet)).padding(.horizontal, 26).padding(.vertical, 4).background(
                AppUI.line)
        }
    }
}
