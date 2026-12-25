import SwiftUI
import AVFoundation

struct Take: Decodable, Identifiable, Equatable {
    let name, text: String
    let seconds: Double
    let star, imported: Bool
    let voice, job: String?
    let created: Double?
    let transcript: String?
    var group: String { String(name.prefix(8)) }
    var number: Int { Int(name.dropLast(4).components(separatedBy:"_V").last ?? "") ?? 0 }
    var id: String { name }
}
struct Voice: Decodable, Identifiable, Equatable {
    let id, name, path, text, note: String
    let preferred: Bool
}
struct RefEdit: Decodable, Equatable {
    let start, end: Double
    let vocals: Bool
    let id: String
}
struct Library: Decodable, Equatable {
    let originalSeconds: Double?
    let edit: RefEdit?
    let refID: String?
    let voices: [Voice]
    let voice: String?
    let timeline: String
    let target: Double?
    let placements: [String]
    let uid, project, base, ref, transcript, note: String
    let rows: [Take]
    let tracks: [String]
    let seconds: Double
    let peaks: [Double]
}

// Keep project drafts, track choices and pinning from the original panel.
let resolvePreferences = UserDefaults(suiteName: "studio.spp.resolveaudio")!

func request(_ data: Data) throws -> Library {
    let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    let action = request["action"] as? String ?? "unknown"
    let inputs = ["text", "transcript", "title", "name"].compactMap { request[$0] as? String }
    func failure(_ text: String, exit: Int32? = nil) -> DiagnosticFailure {
        DiagnosticLogger.shared.failure(text, context: "Resolve \(action)", file: "resolve.log",
                                        exit: exit, privateValues: inputs)
    }
    let job = Process()
    guard let resources = Bundle.main.resourceURL else { throw failure("工作台资源不可用") }
    let bridge = resources.appendingPathComponent("resolve/bridge.py")
    job.executableURL = resources.appendingPathComponent("runtime/python/bin/python3.11")
    var env = ProcessInfo.processInfo.environment
    env.removeValue(forKey:"PYTHONHOME")
    env.removeValue(forKey:"PYTHONPATH")
    env["PYTHONNOUSERSITE"] = "1"
    env["SPP_STUDIO_RESOURCES"] = resources.path
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env["PYTHONUTF8"] = "1"
    job.environment = env
    job.arguments = ["-B", bridge.path]
    let result: (stdout: Data, stderr: String)
    do { result = try job.capture(input: data) }
    catch { throw failure("无法启动达芬奇桥接：\(error.localizedDescription)") }
    let status = job.terminationStatus
    guard status == 0 else {
        throw failure(result.stderr.isEmpty ? "达芬奇桥接异常退出（退出码 \(status)）" : result.stderr, exit: status)
    }
    do { return try JSONDecoder().decode(Library.self, from: result.stdout) }
    catch {
        // stdout can hold the full project library. Never put it in diagnostics.
        let reason = "达芬奇返回的数据格式异常，请刷新项目"
        throw failure(result.stderr.isEmpty ? reason : reason + "\n" + result.stderr, exit: status)
    }
}

@MainActor final class ResolveModel: ObservableObject {
    @discardableResult
    func report(_ text: String, action: String) -> String {
        DiagnosticLogger.shared.failure(text, context: "Resolve " + action, file: "resolve.log").summary
    }

    @Published var showVoices = false
    @Published var search = ""
    @Published var filter = 0
    @Published var voiceQuery = ""
    @Published var openScripts = Set<String>()
    @Published var selectedBatch = [String:String]()
    var latestBatch: String?

    @Published var library: Library?
    @Published var busy = ""
    @Published var message = ""
    @Published var draft = "" {
        didSet { if let uid = library?.uid { resolvePreferences.set(draft,forKey:"draft." + uid) } }
    }
    @Published var generating = ""
    @Published var processing = ""
    @Published var transcribing = false
    private var editToken = UUID()
    func prepare(_ selection:ClosedRange<Double>, vocals:Bool, restore:Bool = false, retry:Bool = false) {
        guard let source = library, processing.isEmpty, busy.isEmpty else { return }
        let token = UUID()
        editToken = token
        revision += 1
        transcribing = false
        message = ""
        if playing == source.ref { stop() }
        let initialText = transcript
        if !retry { processing = vocals ? "分离人声" : "裁切中" }
        Task {
            defer {
                if editToken == token { processing = ""; transcribing = false }
            }
            func payload(_ action:String,_ current:Library) throws -> Data {
                let args:[String:Any] = ["action":action, "uid":source.uid, "base":source.base,
                    "expectedRef":current.ref, "refID":current.refID ?? "", "editID":current.edit?.id ?? "", "transcript":initialText,
                    "start":selection.lowerBound,"end":selection.upperBound,"vocals":vocals]
                return try JSONSerialization.data(withJSONObject:args)
            }
            do {
                var cut = source
                if !retry {
                    let data = try payload("trim",source)
                    cut = try await Task.detached { try request(data) }.value
                    guard token == editToken, library?.uid == source.uid, library?.base == source.base else { return }
                    library = cut
                    transcript = cut.transcript
                    processing = ""
                    if restore && !cut.transcript.isEmpty { message = "已还原完整参考音"; return }
                }
                transcribing = true
                let before = transcript
                let input = try payload("asr",cut)
                let updated = try await Task.detached { try request(input) }.value
                guard token == editToken, library?.uid == source.uid, library?.edit?.id == cut.edit?.id,
                      library?.refID == cut.refID, library?.ref == cut.ref else { return }
                if transcript == before { transcript = updated.transcript }
                message = vocals ? "已分离人声并转写" : "已转写选中范围"
                stamp = nil
            } catch {
                if token == editToken {
                    message = (transcribing ? "转写失败，可手填原话或重试 · " : "保留原参考音 · ") + error.localizedDescription
                }
            }
        }
    }
    @Published var paused = false
    private var stamp: Date?
    private var jobID = ""
    private var jobCount = 0
    private var generatingUID = ""
    func checkLibrary() {
        guard let base = library?.base, busy.isEmpty, !backgroundRefresh, !dragging, pendingDrops == 0 else { return }
        let url = URL(fileURLWithPath:base).appendingPathComponent("_assets/library.json")
        let date = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        if date != stamp { stamp = date; send("refresh",silent:true) }
    }
    func generate(more:String = "") {
        guard let source = library, generating.isEmpty, busy.isEmpty, processing.isEmpty, !transcribing else { return }
        jobID = UUID().uuidString
        generatingUID = source.uid
        jobCount = more.isEmpty ? count : 1
        let payload:[String:Any] = ["action":"generate","uid":source.uid,"base":source.base,
            "timeline":source.timeline,"name":more,"count":jobCount,"text":draft,"transcript":transcript,"expectedRef":source.ref,"refID":source.refID ?? "","job":jobID]
        guard let data = try? JSONSerialization.data(withJSONObject:payload) else { return }
        generating = "抽卡中 1/\(jobCount)"
        message = ""
        showVoices = false
        Task {
            defer { generating = ""; stamp = nil }
            do {
                let result = try await Task.detached { try request(data) }.value
                guard library?.uid == source.uid, library?.base == source.base else { return }
                // The job result may predate a new capture. Only a fresh library
                // read can update the selected transcript.
                message = "已生成 \(result.rows.filter { $0.job == jobID }.count) 段"
                send("refresh",silent:true)
            } catch { message = error.localizedDescription }
        }
    }
    @Published var transcript = ""
    @Published var playing = ""
    @Published var track = 1 {
        didSet { if let uid = library?.uid { resolvePreferences.set(track,forKey:"track." + uid) } }
    }
    @Published var count = 3
    @Published var checked = Set<String>()
    @Published var progress = 0.0
    var player: AVAudioPlayer?
    func stop() {
        player?.stop()
        player = nil
        paused = false
        playing = ""
        progress = 0
    }
    func play(_ path:String) {
        if playing == path, let p = player {
            if paused { paused = !p.play() } else { p.pause(); paused = true }
            return
        }
        stop()
        do {
            let audio = try AVAudioPlayer(contentsOf: URL(fileURLWithPath:path))
            guard audio.play() else { message = report("无法播放", action: "preview"); return }
            player = audio
            playing = path
        } catch { message = report(error.localizedDescription, action: "preview") }
    }
    private var revision = 0
    private var backgroundRefresh = false
    private var dragging = false
    private var pendingDrops = 0

    func beginDrag(_ take: Take) -> (Bool) -> Void {
        guard let origin = library else { return { _ in } }
        dragging = true
        return { [self] accepted in
            dragging = false
            guard accepted, library?.uid == origin.uid, library?.timeline == origin.timeline,
                  library?.base == origin.base else { return }
            send("drop", name:take.name, origin:origin)
        }
    }

    func send(_ action:String, name:String = "", title:String = "", folder:String = "", silent:Bool = false, origin:Library? = nil) {
        guard busy.isEmpty else { return }
        if ["capture","current","io","useVoice","reuse","folder"].contains(action) {
            guard processing.isEmpty else { return }
            editToken = UUID()
            transcribing = false
        }
        if silent && (backgroundRefresh || dragging || pendingDrops > 0 || !processing.isEmpty) { return }
        let quiet = silent || action == "drop"
        revision += 1
        let token = revision
        if silent { backgroundRefresh = true }
        if ["useVoice","reuse","current","io","capture","folder"].contains(action) { stop() }
        let payload: [String:Any] = ["track":track, "action":action, "uid":library?.uid ?? "", "base":library?.base ?? "",
            "expectedRef":library?.ref ?? "", "refID":library?.refID ?? "",
            "timeline":origin?.timeline ?? library?.timeline ?? "", "before":origin?.placements ?? [],
            "title":title, "name":name, "names":Array(checked), "count":count, "text":draft, "transcript":transcript, "folder":folder]
        guard let data = try? JSONSerialization.data(withJSONObject:payload) else { return }
        if action == "drop" { pendingDrops += 1 }
        if !quiet {
            busy = "正在处理…"
            message = ""
        }
        Task {
            defer {
                if action == "drop" { pendingDrops -= 1 }
                if silent { backgroundRefresh = false }
                if !quiet { busy = "" }
            }
            do {
                let next = try await Task.detached { try request(data) }.value
                guard token == revision else { return }
                if next.uid != library?.uid || next.base != library?.base {
                    editToken = UUID()
                    processing = ""
                    transcribing = false
                    checked.removeAll()
                    search = ""
                    filter = 0
                    openScripts.removeAll()
                    selectedBatch.removeAll()
                    latestBatch = nil
                    let last = resolvePreferences.string(forKey:"draft." + next.uid) ?? ""
                    library = next
                    draft = last
                    transcript = next.transcript
                    track = max(1,resolvePreferences.integer(forKey:"track." + next.uid))
                    message = ""
                    stop()
                }
                if next.ref != library?.ref || next.refID != library?.refID || next.edit?.id != library?.edit?.id {
                    if playing == library?.ref { stop() }
                    editToken = UUID()
                    transcribing = false
                    transcript = next.transcript
                } else if next.transcript != library?.transcript && transcript == library?.transcript {
                    transcript = next.transcript
                }
                if track > next.tracks.count || library?.uid != next.uid { track = 1 }
                if next != library { library = next }
                if !generating.isEmpty && next.uid == generatingUID {
                    let done = next.rows.filter { $0.job == jobID }.count
                    let label = "抽卡中 \(min(jobCount,done+1))/\(jobCount)"
                    if label != generating { generating = label }
                }
                if action == "saveVoice" { showVoices = true }
                if action == "import" { checked.subtract(next.rows.filter(\.imported).map(\.name)) }
                if action == "drop", !next.note.isEmpty { checked.remove(name) }
                if !quiet || (!silent && !next.note.isEmpty) { message = next.note }
            } catch {
                if token == revision && (!silent || library == nil) { message = error.localizedDescription }
            }
        }
    }
}

struct Peaks: View {
    let values: [Double]
    let progress: Double
    var body: some View {
        Canvas { ctx, size in
            let scale = max(1,values.max() ?? 0)
            let n = max(1,Int(size.width / 3))
            for i in 0..<n {
                let fraction = Double(i)/Double(n)
                let value = values.isEmpty ? 0 : values[Int(fraction * Double(values.count))] / scale
                let h = max(1, sqrt(value) * size.height)
                ctx.fill(Path(CGRect(x:fraction*size.width,y:(size.height-h)/2,width:1.6,height:h)),
                         with:.color(fraction < progress ? AppUI.signal : AppUI.ink.opacity(values.isEmpty ? 0.25 : 0.85)))
            }
        }.frame(height:25)
    }
}

// A real file drag works on the first mouse-down even when Resolve has focus.
// Only a click released without starting a drag should audition the waveform.
struct TakeInput: NSViewRepresentable {
    let path: String
    let begin: () -> (Bool) -> Void
    var seek: ((Double) -> Void)? = nil

    final class Surface: NSView, NSDraggingSource {
        var input: TakeInput?
        private var anchor: NSPoint?
        private var finish: ((Bool) -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor:.openHand) }
        override func mouseDown(with event: NSEvent) {
            anchor = event.locationInWindow
        }
        override func mouseDragged(with event: NSEvent) {
            let point = event.locationInWindow
            guard let anchor, let input, hypot(point.x-anchor.x, point.y-anchor.y) >= 4 else { return }
            self.anchor = nil
            let item = NSDraggingItem(pasteboardWriter:URL(fileURLWithPath:input.path) as NSURL)
            let icon = NSWorkspace.shared.icon(forFile:input.path)
            let local = convert(point,from:nil)
            item.setDraggingFrame(NSRect(x:local.x-16,y:local.y-16,width:32,height:32),contents:icon)
            finish = input.begin()
            beginDraggingSession(with:[item],event:event,source:self)
        }
        override func mouseUp(with event: NSEvent) {
            defer { anchor = nil }
            guard anchor != nil, bounds.width > 0 else { return }
            let point = convert(event.locationInWindow,from:nil)
            if bounds.contains(point) { input?.seek?(min(0.999,point.x/bounds.width)) }
        }
        func draggingSession(_ session:NSDraggingSession, sourceOperationMaskFor context:NSDraggingContext) -> NSDragOperation {
            .copy
        }
        func draggingSession(_ session:NSDraggingSession, endedAt point:NSPoint, operation:NSDragOperation) {
            finish?(!operation.isEmpty)
            finish = nil
        }
    }
    func makeNSView(context:Context) -> Surface { Surface() }
    func updateNSView(_ view:Surface, context:Context) {
        view.input = self
        view.toolTip = (seek == nil ? "" : "点击定位试听，") + "拖到达芬奇时间线，自动归入 Master / SPPAUDIO"
    }
}

struct TakeWave: View {
    let path:String
    let progress:Double
    @State private var samples:[Double] = []
    nonisolated static func read(_ path:String) -> [Double] {
        guard let file = try? AVAudioFile(forReading:URL(fileURLWithPath:path)),
              let buf = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:8192) else { return [] }
        var bins = [Double](repeating:0,count:96)
        while file.framePosition < file.length {
            let start = file.framePosition
            guard (try? file.read(into:buf)) != nil, buf.frameLength > 0, let data = buf.floatChannelData else { break }
            for i in stride(from:0,to:Int(buf.frameLength),by:16) {
                let j = min(95,Int((start + Int64(i))*96/file.length))
                bins[j] = max(bins[j],abs(Double(data[0][i])))
            }
        }
        return bins
    }
    var body: some View {
        Peaks(values:samples,progress:progress)
        .task(id:path) {
            let file = path
            samples = await Task.detached(priority:.utility) { TakeWave.read(file) }.value
        }
    }
}

struct WaveInput: NSViewRepresentable {
    var event: (Double, Double, Double, Bool) -> Void
    final class Surface: NSView {
        var handler: ((Double, Double, Double, Bool) -> Void)?
        private var anchor: Double?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds,cursor:.crosshair) }
        override func mouseDown(with event:NSEvent) {
            anchor = convert(event.locationInWindow,from:nil).x
        }
        override func mouseDragged(with event:NSEvent) { dispatch(event,false) }
        override func mouseUp(with event:NSEvent) { dispatch(event,true); anchor = nil }
        private func dispatch(_ event:NSEvent,_ final:Bool) {
            guard let anchor, bounds.width > 0 else { return }
            handler?(anchor,convert(event.locationInWindow,from:nil).x,bounds.width,final)
        }
    }
    func makeNSView(context:Context) -> Surface {
        let view = Surface()
        view.toolTip = "拖选范围，松手转写。拖动橙色手柄微调，点选区试听"
        view.handler = event
        return view
    }
    func updateNSView(_ view:Surface, context:Context) { view.handler = event }
}

struct ReferenceWave: View {
    @ObservedObject var m: ResolveModel
    @State private var preview: ClosedRange<Double>?
    @State private var mode = 0

    private var length: Double { m.library?.originalSeconds ?? 0 }
    private var saved: ClosedRange<Double> {
        (m.library?.edit?.start ?? 0)...(m.library?.edit?.end ?? length)
    }
    private var range: ClosedRange<Double> { preview ?? saved }
    private var vocals: Bool { m.library?.edit?.vocals ?? false }
    private var working: Bool { !m.processing.isEmpty }
    private func handle(_ origin:Double, _ x:Double, _ width:Double, _ final:Bool) {
        defer { if final { mode = 0; preview = nil } }
        guard length > 0, !working, let ref = m.library?.ref else { return }
        let scale = length / width
        let anchor = min(length,max(0,origin*scale))
        let point = min(length,max(0,x*scale))
        let gap = min(0.25,length)
        if mode == 0 && abs(x-origin) < 2 {
            guard final, saved.contains(point) else { return }
            if m.playing != ref || m.paused { m.play(ref) }
            if let p = m.player {
                p.currentTime = min(p.duration,point-saved.lowerBound)
                m.progress = p.currentTime / p.duration
            }
            return
        }
        let left = abs(saved.lowerBound-anchor)
        let right = abs(saved.upperBound-anchor)
        let kind = min(left,right) <= 10*scale ? (left < right ? 1 : 2) : 3
        if m.playing == ref { m.stop() }
        let next: ClosedRange<Double>
        if kind == 1 {
            next = min(point,max(0,saved.upperBound-gap))...saved.upperBound
        } else if kind == 2 {
            next = saved.lowerBound...max(point,min(length,saved.lowerBound+gap))
        } else {
            let lo = min(min(anchor,point),length-gap)
            next = lo...min(length,max(max(anchor,point),lo+gap))
        }
        if final {
            if next != saved { m.prepare(next,vocals:vocals) }
        } else {
            mode = kind
            preview = next
        }
    }
    private func grip(_ x:Double) -> some View {
        Capsule().fill(AppUI.signal).frame(width:7,height:38)
            .overlay(Capsule().fill(AppUI.paper).frame(width:1.5,height:14))
            .offset(x:x-3.5)
    }
    var body: some View {
        VStack(spacing:6) {
            HStack(spacing:14) {
                Button { if let path = m.library?.ref { m.play(path) } } label: {
                    Image(systemName:m.library?.ref == m.playing && length > 0 && !m.paused ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size:24))
                }.buttonStyle(.plain).disabled(length <= 0 || working).help("试听已选范围")
                GeometryReader { geo in
                    let scale = geo.size.width / max(0.00001,length)
                    let left = range.lowerBound * scale
                    let right = range.upperBound * scale
                    ZStack(alignment:.leading) {
                        Peaks(values:m.library?.peaks ?? [],progress:0).opacity(0.22)
                        if length > 0 {
                            Rectangle().fill(AppUI.signal.opacity(0.09)).frame(width:right-left).offset(x:left)
                            Peaks(values:m.library?.peaks ?? [],progress:0)
                                .mask(alignment:.leading) { Rectangle().frame(width:right-left).offset(x:left) }
                            if m.playing == m.library?.ref && preview == nil {
                                Rectangle().fill(AppUI.signal).frame(width:2).offset(x:left+(right-left)*m.progress)
                            }
                            grip(left)
                            grip(right)
                        }
                    }.frame(width:geo.size.width,height:40).contentShape(Rectangle())
                        .overlay { WaveInput(event:handle) }
                }.frame(height:40)
                Text(String(format:"%.2f s",range.upperBound-range.lowerBound))
                    .font(.system(size:11,design:.monospaced)).frame(width:62,alignment:.trailing)
            }
            if length > 0 {
                HStack(spacing:11) {
                    Text(String(format:"%.2f – %.2f",range.lowerBound,range.upperBound))
                        .font(.system(size:11,design:.monospaced)).foregroundStyle(AppUI.dim)
                    if working || m.transcribing {
                        ProgressView().controlSize(.mini)
                        Text(working ? m.processing : "转写中").font(.caption)
                    } else {
                        Text("拖选裁切").font(.caption).foregroundStyle(AppUI.dim)
                    }
                    Spacer()
                    Toggle("人声分离",isOn:Binding(get:{vocals},set:{ m.prepare(saved,vocals:$0) }))
                        .toggleStyle(.checkbox).disabled(working)
                        .help("只保留选区内的人声，并重新转写。关闭后恢复这段原声")
                    Button("还原") { m.prepare(0...length,vocals:false,restore:true) }
                        .disabled(working || (!vocals && saved == 0...length))
                        .help("恢复完整原声和裁切前的原话")
                    Button { m.prepare(saved,vocals:vocals,retry:true) } label: {
                        Image(systemName:"arrow.clockwise")
                    }.buttonStyle(.plain).disabled(working || m.transcribing).help("重新转写当前参考音")
                }.font(.system(size:12)).frame(height:22)
            }
        }
    }
}

struct DraftEditor: View {
    @Binding var text: String
    let limit: CGFloat
    var body: some View {
        // Match the editor's line padding and count the insertion line after Return.
        Text(verbatim:text + "\u{200B}")
            .font(.system(size:15)).lineSpacing(2)
            .padding(.horizontal,5).fixedSize(horizontal:false,vertical:true)
            .hidden().accessibilityHidden(true)
            .frame(maxWidth:.infinity,minHeight:60,maxHeight:limit-14,alignment:.topLeading)
            .fixedSize(horizontal:false,vertical:true)
            .overlay {
                TextEditor(text:$text).font(.system(size:15)).scrollContentBackground(.hidden)
            }
            .padding(7)
            .background(.white.opacity(0.85),in:RoundedRectangle(cornerRadius:6))
            .overlay(alignment:.topLeading) {
                if text.isEmpty {
                    Text("输入要生成的口播或旁白…").foregroundStyle(.tertiary).padding(11).allowsHitTesting(false)
                }
            }
    }
}

struct ScriptGroup: Identifiable {
    let text:String
    let batches:[[Take]]
    let title:String
    let ambiguous:Bool

    // The title is presentation only. Equal openings must not merge scripts.
    static func opening(_ text:String) -> String {
        let first = text.split(whereSeparator: { $0.isNewline || "。！？!?".contains($0) })
            .first.map(String.init)?.trimmingCharacters(in:.whitespaces) ?? text
        if first.count <= 26 { return first }
        let prefix = first.prefix(26)
        if let end = prefix.lastIndex(where:{ "，,；; ".contains($0) }), prefix[..<end].count >= 12 {
            return String(prefix[..<end]) + "…"
        }
        return String(prefix) + "…"
    }

    func selected(_ group:String?) -> [Take] {
        batches.first { $0.first?.group == group } ?? batches[0]
    }
    var id:String { text }
    var count:Int { batches.reduce(0) { $0 + $1.count } }

    static func collect(_ items:[Take]) -> [Self] {
        var order = [String]()
        var scripts = [String:[String]]()
        var buckets = [String:[Take]]()
        for item in items {
            if scripts[item.text] == nil { order.append(item.text) }
            if buckets[item.group] == nil { scripts[item.text, default:[]].append(item.group) }
            buckets[item.group, default:[]].append(item)
        }
        let titles = order.map(opening)
        let matches = Dictionary(grouping:titles,by:{ $0 })
        return zip(order,titles).map { text,title in
            let batches = scripts[text]!.map { buckets[$0]!.sorted { $0.number < $1.number } }
            return Self(text:text,batches:batches,title:title,ambiguous:matches[title]!.count > 1)
        }
    }
}

struct ResolveWorkspace: View {
    @ObservedObject var m: ResolveModel
    @State private var menuIssue = ""
    @AppStorage("panelPinned", store: resolvePreferences) private var pinned = false
    @FocusState private var browsing: Bool
    private var scripts:[ScriptGroup] { ScriptGroup.collect(items) }
    private func showLatest() {
        m.openScripts.removeAll()
        if let first = scripts.first {
            m.openScripts.insert(first.text)
            m.selectedBatch[first.text] = nil
        }
    }
    private func playKey(_ key: KeyPress) -> KeyPress.Result {
        guard browsing, !m.showVoices, key.modifiers.intersection([.command,.control,.option]).isEmpty else { return .ignored }
        let all = scripts.filter { m.openScripts.contains($0.text) }
            .flatMap { $0.selected(m.selectedBatch[$0.text]) }
        guard !all.isEmpty, let base = m.library?.base else { return .ignored }
        let index = all.firstIndex { m.playing == base + "/" + $0.name }
        var target = index ?? 0
        switch key.key {
        case .space: break
        case .upArrow: target = max(0,(index ?? 1)-1)
        case .downArrow: target = min(all.count-1,(index ?? -1)+1)
        default:
            guard let n = Int(key.characters), n > 0,
                  let match = all.firstIndex(where:{ $0.group == all[target].group && $0.number == n }) else { return .ignored }
            target = match
        }
        if target != index || key.key == .space { m.play(base + "/" + all[target].name) }
        return .handled
    }
    @State private var voiceTitle = ""
    @State private var saving = false
    @State private var sourceTake = ""
    private var voices: [Voice] {
        (m.library?.voices ?? []).filter {
            m.voiceQuery.isEmpty || ($0.name + $0.note + $0.text).localizedCaseInsensitiveContains(m.voiceQuery)
        }
    }
    func beginSave(_ take: String = "") {
        sourceTake = take
        voiceTitle = ""
        saving = true
    }
    func tab(_ title:String, _ isVoices:Bool, _ count:Int) -> some View {
        let active = m.showVoices == isVoices
        return Button {
            if !active { m.stop(); m.showVoices = isVoices }
        } label: {
            HStack(alignment:.firstTextBaseline,spacing:5) {
                Text(title).font(.system(size:19,weight:active ? .bold : .semibold))
                Text(String(count)).font(.system(size:12,weight:.medium,design:.monospaced))
                    .foregroundStyle(active ? AppUI.signal : AppUI.dim)
            }.padding(.bottom,6)
             .overlay(alignment:.bottomLeading) {
                 if active { Rectangle().fill(AppUI.signal).frame(width:25,height:3) }
             }
        }.buttonStyle(.plain).foregroundStyle(active ? AppUI.ink : AppUI.dim)
    }
    func voiceRow(_ voice:Voice) -> some View {
        HStack(spacing:12) {
            playButton(voice.path)
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text(voice.name).font(.system(size:15,weight:.semibold)).lineLimit(1)
                    if voice.preferred { Text("工作台默认").font(.system(size:11)).foregroundStyle(AppUI.dim) }
                }
                Text(voice.note.isEmpty ? (voice.text.isEmpty ? "使用时自动转写" : voice.text) : voice.note)
                    .lineLimit(2).font(.system(size:13)).foregroundStyle(AppUI.dim)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button("用作参考音") { m.send("useVoice",name:voice.id) }.buttonStyle(StudioButton()).disabled(!m.processing.isEmpty)
        }.padding(.vertical,9).padding(.horizontal,4)
            .background(m.playing == voice.path ? AppUI.signal.opacity(0.09) : .clear)
    }
    private var items: [Take] {
        (m.library?.rows ?? []).filter { row in
            (m.search.isEmpty || row.text.localizedCaseInsensitiveContains(m.search) || row.name.contains(m.search)) &&
            [true,row.star,!row.imported,row.imported][m.filter]
        }
    }
    func playButton(_ path:String) -> some View {
        Button { browsing = true; m.play(path) } label: {
            Image(systemName:!path.isEmpty && m.playing == path && !m.paused ? "pause.circle.fill" : "play.circle.fill")
                .font(.system(size:24)).foregroundStyle(m.playing == path && !path.isEmpty ? AppUI.signal : AppUI.ink)
        }.buttonStyle(.plain).disabled(path.isEmpty).help("试听 / 暂停")
    }
    func row(_ take:Take) -> some View {
        let path = (m.library?.base ?? "") + "/" + take.name
        return HStack(spacing:10) {
            Toggle("", isOn: Binding(get:{m.checked.contains(take.name)},set:{ on in
                if on { m.checked.insert(take.name) } else { m.checked.remove(take.name) }
            })).labelsHidden().toggleStyle(.checkbox)
            playButton(path)
            HStack(spacing:10) {
                Text(String(format:"%02d",take.number)).font(.system(size:13,weight:.semibold,design:.monospaced))
                Text(String(format:"%.1f 秒",take.seconds)).font(.system(size:12)).monospacedDigit()
                    .foregroundStyle(AppUI.dim).frame(width:51,alignment:.trailing)
                if let target = m.library?.target {
                    Text(String(format:"%+.2f",take.seconds - target))
                        .font(.system(size:11,design:.monospaced))
                        .foregroundStyle(abs(take.seconds-target)<0.15 ? AppUI.signal : AppUI.dim)
                        .help("相对当前 I/O 范围的秒数差，负数更短")
                }
                Image(systemName:"hand.draw").font(.system(size:14)).foregroundStyle(AppUI.dim)
            }.fixedSize().frame(height:28)
                .overlay { TakeInput(path:path,begin:{ m.beginDrag(take) }) }
            TakeWave(path:path,progress:m.playing == path ? m.progress : 0)
                .frame(maxWidth:.infinity).opacity(m.playing == path ? 1 : 0.72)
                .overlay {
                    TakeInput(path:path,begin:{ m.beginDrag(take) }) { ratio in
                        browsing = true
                        if m.playing != path || m.paused { m.play(path) }
                        if let p = m.player { p.currentTime = p.duration * ratio; m.progress = ratio }
                    }
                }
            Image(systemName:"checkmark.circle").foregroundStyle(AppUI.dim)
                .help("已导入达芬奇").opacity(take.imported ? 1 : 0).accessibilityHidden(!take.imported)
            Button { m.send("star", name:take.name) } label: {
                Image(systemName:take.star ? "star.fill" : "star").foregroundStyle(take.star ? AppUI.signal : AppUI.dim)
            }.buttonStyle(.plain)
        }.padding(.vertical,5).padding(.horizontal,8)
            .background(m.playing == path ? AppUI.signal.opacity(0.08) : .clear,in:RoundedRectangle(cornerRadius:6))
            .contextMenu {
            Button("复用这条的参考音") { m.send("reuse", name:take.name) }
            Button("将这段口播存为声音模板") { beginSave(take.name) }
            Button("复用文案") { m.draft = take.text }
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)]) }
        }
    }
    private func batchTitle(_ takes:[Take], latest:Bool) -> String {
        let take = takes[0]
        let date = take.created.map { Date(timeIntervalSince1970:$0).formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()) } ?? ""
        let voice = take.voice?.isEmpty == false ? take.voice! : String((take.transcript ?? "").prefix(12))
        let warning = takes.contains { $0.seconds == 96 } ? "检查原话" : ""
        return [latest ? "最新" : "",date,voice,"\(takes.count) 段",warning]
            .filter { !$0.isEmpty }.joined(separator:"  ·  ")
    }

    private func batch(_ script:ScriptGroup) -> some View {
        let takes = script.selected(m.selectedBatch[script.text])
        let head = takes[0]
        let latest = head.group == script.batches.first?.first?.group
        return VStack(alignment:.leading,spacing:2) {
            HStack(spacing:9) {
                if script.batches.count > 1 {
                    Menu {
                        ForEach(script.batches,id:\.first?.group) { batch in
                            let title = batchTitle(batch, latest:batch[0].group == script.batches[0][0].group)
                            Button {
                                if takes.contains(where:{ m.playing == (m.library?.base ?? "") + "/" + $0.name }) { m.stop() }
                                m.selectedBatch[script.text] = batch[0].group
                                browsing = true
                            } label: {
                                if batch[0].group == head.group { Label(title,systemImage:"checkmark") }
                                else { Text(title) }
                            }
                        }
                    } label: {
                        Text(latest ? "最新一批" : "历史批次")
                    }.menuStyle(.borderlessButton).fixedSize().help("切换这条文案的不同批次")
                }
                if let created = head.created {
                    Text(Date(timeIntervalSince1970:created),format:.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
                        .monospacedDigit().fixedSize()
                }
                if let voice = head.voice, !voice.isEmpty { Text(voice).lineLimit(1) }
                if takes.contains(where:{ $0.seconds == 96 }) {
                    Label("检查原话",systemImage:"exclamationmark.triangle").foregroundStyle(AppUI.signal)
                        .help("有候选达到 96 秒生成上限，建议重新转写并核对参考音")
                }
                Spacer(minLength:0)
                Button {
                    m.generate(more:head.name)
                } label: {
                    Label("再抽一段",systemImage:"plus")
                }.buttonStyle(.plain).fixedSize()
                    .disabled(!m.processing.isEmpty || m.transcribing || !m.generating.isEmpty)
                    .help("使用当前批次的文案、参考音和参数")
            }.font(.system(size:12)).foregroundStyle(AppUI.dim)
                .padding(.horizontal,8).frame(height:26).help(head.transcript ?? "")
            ForEach(takes) { take in row(take).id(take.id) }
        }.padding(.leading,8).padding(.trailing,4).padding(.bottom,8)
    }

    func scriptRow(_ script:ScriptGroup) -> some View {
        let expanded = m.openScripts.contains(script.text)
        return VStack(spacing:0) {
            Button {
                if expanded { m.openScripts.remove(script.text) } else { m.openScripts.insert(script.text) }
            } label: {
                HStack(spacing:8) {
                    Image(systemName:expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size:10,weight:.semibold)).frame(width:10)
                        .foregroundStyle(expanded ? AppUI.signal : AppUI.dim)
                    Text(script.title).font(.system(size:14,weight:expanded ? .semibold : .medium))
                        .lineLimit(1).truncationMode(.tail)
                    if script.ambiguous {
                        Text("\(script.text.count) 字").font(.caption).foregroundStyle(AppUI.dim).fixedSize()
                    }
                    Spacer(minLength:0)
                    Text(script.batches.count == 1 ? "\(script.count) 段" : "\(script.batches.count) 批  ·  \(script.count) 段")
                        .font(.system(size:12)).monospacedDigit().foregroundStyle(AppUI.dim).fixedSize()
                }.frame(height:36).padding(.horizontal,10).contentShape(Rectangle())
            }.buttonStyle(.plain).help(script.text)
            if expanded { batch(script) }
            else { Divider().opacity(0.55).padding(.leading,28) }
        }.background(expanded ? Color.white.opacity(0.82) : .clear,in:RoundedRectangle(cornerRadius:9))
            .padding(.trailing,4)
    }
    private var resolveRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.blackmagic-design.DaVinciResolve").isEmpty
    }

    private func connect() {
        if !resolveRunning {
            guard
                let url = NSWorkspace.shared.urlForApplication(
                    withBundleIdentifier: "com.blackmagic-design.DaVinciResolve")
            else {
                m.message = m.report("没有找到 DaVinci Resolve，请先安装达芬奇。", action: "launch")
                return
            }
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
                if let error { DispatchQueue.main.async { m.message = m.report(error.localizedDescription, action: "launch") } }
            }
        } else {
            m.send("refresh")
        }
    }

    private var project: some View {
        HStack(spacing: 10) {
            Image(systemName: "film")
            Text(m.library?.project ?? "未连接时间线")
                .font(AppUI.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                .help(m.library?.project ?? "请在达芬奇中打开工程和时间线")
            Spacer()
            HStack(spacing: 16) {
                Button {
                    pinned.toggle()
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .foregroundStyle(pinned ? AppUI.tone : AppUI.ink)
                }.help("仅在达芬奇页置顶")
                Button {
                    let dialog = NSOpenPanel()
                    dialog.canChooseFiles = false
                    dialog.canChooseDirectories = true
                    dialog.prompt = "选为工程根目录"
                    if dialog.runModal() == .OK, let url = dialog.url { m.send("folder", folder: url.path) }
                } label: {
                    Image(systemName: "folder")
                }.help("指定工程根目录")
            }.buttonStyle(.plain)
        }
    }

    private var reference: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("参考音").font(AppUI.sectionTitle)
                Spacer(minLength: 4)
                Button("选中片段") { m.send("capture") }.buttonStyle(StudioButton()).disabled(m.library == nil)
                    .help("提取时间线上选中的一个或多个片段，按时间顺序拼接")
                Menu {
                    ForEach(Array((m.library?.tracks ?? []).enumerated()), id: \.offset) { i, label in
                        Button {
                            m.track = i + 1
                        } label: {
                            if i + 1 == m.track { Label(label, systemImage: "checkmark") } else { Text(label) }
                        }
                    }
                } label: {
                    Text("A\(m.track)")
                }.fixedSize().help("选择当前单片段和 I/O 范围使用的音轨")
                Button("当前单片段") { m.send("current") }.buttonStyle(StudioButton())
                    .help("提取所选音轨上播放头所在的完整片段").disabled(m.library?.tracks.isEmpty != false)
                Button("I/O 范围") { m.send("io") }.buttonStyle(StudioButton(kind: .dark))
                    .help("提取所选音轨入点到出点之间的原声").disabled(m.library?.tracks.isEmpty != false)
            }
            .disabled(!m.processing.isEmpty)
            ReferenceWave(m: m)
            HStack {
                Text("建议音频时长 5–15 秒").font(.system(size: 12)).foregroundStyle(AppUI.dim)
                    .help("建议选用清晰的单人讲话。Qwen3-TTS 支持 3 秒快速克隆。")
                if let voice = m.library?.voice, !voice.isEmpty {
                    Text("·  " + voice).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                Spacer()
                Button {
                    beginSave()
                } label: {
                    Label("存为声音模板", systemImage: "plus")
                }
                .font(.system(size: 12, weight: .medium)).buttonStyle(.plain)
                .disabled((m.library?.seconds ?? 0) <= 0 || !m.processing.isEmpty || m.transcribing)
            }
            TextField("参考音原话 · 拖选波形后自动转写，也可以手动填写", text: $m.transcript, axis: .vertical)
                .disabled(!m.processing.isEmpty)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(2...6).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10).background(.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                .help("可直接校对转写内容，原话应与参考音一致")
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("新文案").font(AppUI.sectionTitle)
                Spacer()
                Text("\(m.draft.count) 字").foregroundStyle(AppUI.dim).font(AppUI.caption)
            }
            DraftEditor(text: $m.draft, limit: 280)
                .accessibilityLabel("配音文案")
        }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            StudioHeader(page: .resolve) {
                Button(action: connect) {
                    Label(
                        resolveRunning ? "刷新项目" : "打开达芬奇",
                        systemImage: resolveRunning ? "arrow.clockwise" : "arrow.up.right")
                }.keyboardShortcut("r")
            }
            Divider().padding(.horizontal, 30)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        project
                        status
                    }
                    if !menuIssue.isEmpty {
                        Text(menuIssue).font(AppUI.caption).foregroundStyle(AppUI.tone).textSelection(.enabled)
                    }
                    Divider()
                    reference
                    Divider()
                    editor
                }
                .padding(.horizontal, 30).padding(.vertical, 20)
            }
            Divider()
            HStack {
                Stepper("抽卡 × \(m.count) 段", value: $m.count, in: 1...5)
                    .fixedSize().help("用同一段文案生成多个声音候选，每段单独保存")
                Spacer()
                Button(m.generating.isEmpty ? "生成口播 ↗" : m.generating) { m.generate() }
                    .buttonStyle(StudioButton(kind: .dark, height: 40))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(
                        !m.processing.isEmpty || m.transcribing || !m.generating.isEmpty
                            || (m.library?.ref ?? "").isEmpty
                            || m.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(.horizontal, 30).frame(height: 72)
        }
    }

    private var status: some View {
        HStack(spacing: 6) {
            if !m.busy.isEmpty {
                ProgressView().controlSize(.small)
                Text(m.busy)
            } else if !m.message.isEmpty {
                Text(m.message.trimmingCharacters(in: .whitespacesAndNewlines))
                    .textSelection(.enabled).lineLimit(2).help(m.message)
                Button {
                    m.message = ""
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.plain).help("关闭提示并显示保存路径")
            } else if let base = m.library?.base {
                Button(base) {
                    let url = URL(fileURLWithPath: base)
                    NSWorkspace.shared.open(
                        FileManager.default.fileExists(atPath: base) ? url : url.deletingLastPathComponent())
                }.buttonStyle(.plain).lineLimit(1).truncationMode(.middle).help("打开音频保存目录")
            }
        }.font(AppUI.caption).foregroundStyle(AppUI.dim)
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                tab("当前项目", false, items.count)
                tab("声音模板", true, voices.count).padding(.leading, 10)
                Spacer()
                Image(systemName: "magnifyingglass").foregroundStyle(AppUI.dim)
                TextField(m.showVoices ? "搜索模板" : "搜索文案", text: m.showVoices ? $m.voiceQuery : $m.search)
                    .textFieldStyle(.plain).font(.system(size: 13)).frame(width: 92)
                if !(m.showVoices ? m.voiceQuery : m.search).isEmpty {
                    Button {
                        if m.showVoices { m.voiceQuery = "" } else { m.search = "" }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain)
                }
            }.frame(height: 72)
            Divider()
            if m.showVoices {
                Text("与声音克隆共享模板").font(AppUI.caption).foregroundStyle(AppUI.dim).frame(height: 50)
            } else {
                HStack(spacing: 7) {
                    ForEach(0..<4, id: \.self) { i in
                        Button(["全部", "收藏", "未导入", "已导入"][i]) { m.filter = i }
                            .buttonStyle(.plain).foregroundStyle(m.filter == i ? AppUI.ink : AppUI.dim)
                            .font(.system(size: 13, weight: m.filter == i ? .semibold : .regular))
                            .padding(.vertical, 3).padding(.horizontal, 7)
                            .background(m.filter == i ? AppUI.ink.opacity(0.07) : .clear, in: Capsule())
                    }
                    Spacer()
                    if !scripts.isEmpty {
                        Button(m.openScripts.isEmpty ? "展开最新" : "全部收起") {
                            if m.openScripts.isEmpty { showLatest() } else { m.openScripts.removeAll() }
                        }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(AppUI.dim)
                    }
                }.frame(height: 50)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if m.showVoices {
                            ForEach(voices) { voice in
                                voiceRow(voice); Divider()
                            }
                        } else {
                            ForEach(scripts) { script in scriptRow(script) }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).overlay {
                    if m.showVoices && voices.isEmpty {
                        Text(m.voiceQuery.isEmpty ? "将参考音存为模板，供其他项目使用" : "没有匹配的模板").foregroundStyle(.secondary)
                    } else if !m.showVoices && items.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "waveform").font(.system(size: 26, weight: .light))
                            Text(m.library?.rows.isEmpty != false ? "生成的口播会显示在这里" : "暂无匹配的音频")
                        }.foregroundStyle(AppUI.dim)
                    }
                }
                .focusable().focused($browsing).focusEffectDisabled()
                .onKeyPress(phases: .down, action: playKey)
                .onChange(of: m.playing) { _, path in
                    if !path.isEmpty { proxy.scrollTo(URL(fileURLWithPath: path).lastPathComponent) }
                }
            }
            Divider()
            Group {
                if m.showVoices {
                    HStack {
                        Text("模板跨项目可用").font(.system(size: 12)).foregroundStyle(AppUI.dim)
                        Spacer()
                        Button("刷新模板") { m.send("refresh") }.buttonStyle(StudioButton())
                    }
                } else {
                    HStack {
                        if let target = m.library?.target, m.checked.isEmpty {
                            Text(String(format: "I/O 目标 %.2f 秒", target)).font(.caption.monospacedDigit())
                        } else {
                            Text("已勾选 \(m.checked.count) 段").foregroundStyle(.secondary)
                        }
                        if !m.checked.isEmpty { Button("取消勾选") { m.checked.removeAll() }.buttonStyle(.link) }
                        Spacer()
                        Button("导入达芬奇 ↗") { m.send("import") }.buttonStyle(StudioButton(kind: .dark, height: 40))
                            .disabled(m.checked.isEmpty).help("将勾选的音频导入媒体池 Master / SPPAUDIO，不插入时间线")
                    }
                }
            }.frame(height: 72)
        }.padding(.horizontal, 22)
    }

    var body: some View {
        StudioColumns(projectLibrary: true) {
            composer
        } sidebar: {
            library
        }
        .background(ResolveWindowPin(pinned: pinned))
        .disabled(!m.busy.isEmpty)
        .task {
            let install = ResolveWidget(
                studio: Bundle.main.bundleURL, home: FileManager.default.homeDirectoryForCurrentUser)
            do {
                _ = try await Task.detached { try install.prepare() }.value
            } catch { menuIssue = m.report(error.localizedDescription, action: "install-menu") }
        }
        .alert("存为声音模板", isPresented: $saving) {
            TextField("模板名称", text: $voiceTitle)
            Button("取消", role: .cancel) {}
            Button("保存") {
                m.voiceQuery = ""
                m.send("saveVoice", name: sourceTake, title: voiceTitle.trimmingCharacters(in: .whitespacesAndNewlines))
            }.disabled(voiceTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text(sourceTake.isEmpty ? "将当前参考音和原话保存到 SPP 音频工作台，所有项目可用。" : "将这段生成的口播和文案保存到 SPP 音频工作台，所有项目可用。")
        }
        .onChange(of: scripts.first?.batches.first?.first?.group, initial: true) { _, latest in
            if m.latestBatch != latest {
                m.latestBatch = latest
                showLatest()
            }
        }
        .onChange(of: m.filter) { _, _ in showLatest() }
        .onChange(of: m.search) { _, _ in showLatest() }
        .onAppear {
            m.send("refresh", silent: m.library != nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if m.busy.isEmpty { m.send("refresh", silent: true) }
        }
        .onReceive(Timer.publish(every: 0.7, on: .main, in: .common).autoconnect()) { _ in m.checkLibrary() }
        .onReceive(Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()) { _ in
            if let p = m.player, !m.paused {
                if p.isPlaying { m.progress = min(1, p.currentTime / p.duration) } else { m.stop() }
            }
        }
    }
}

/// Pin only the Studio window that owns this page, never a sheet or another app.
private struct ResolveWindowPin: NSViewRepresentable {
    let pinned: Bool
    final class Anchor: NSView {
        var pinned = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.level = pinned ? .floating : .normal
        }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { window?.level = .normal }
            super.viewWillMove(toWindow: newWindow)
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        guard view.pinned != pinned else { return }
        view.pinned = pinned
        view.window?.level = pinned ? .floating : .normal
    }
}