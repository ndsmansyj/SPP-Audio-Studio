import JavaScriptCore
import SwiftUI

enum WaveStyle: String, CaseIterable {
    case record, rings, track

    var label: String {
        switch self {
        case .record: return "唱片"
        case .rings: return "交叠圆环"
        case .track: return "指针波形"
        }
    }
    var next: Self {
        switch self {
        case .record: return .rings
        case .rings: return .track
        case .track: return .record
        }
    }
}

final class WaveEngine: ObservableObject {
    private let context = JSContext()!
    private var frame: JSValue?
    init(source: URL? = Bundle.main.url(forResource: "interval-wave", withExtension: "cjs")) {
        if let source, let code = try? String(contentsOf: source, encoding: .utf8) {
            context.evaluateScript(code)
            frame = context.evaluateScript("makeIntervalWave()")
        }
    }
    func points(time: Double, bands: Bands, bars: Int, style: WaveStyle = .record) -> [Double] {
        frame?.call(withArguments: [time, bands.low, bands.mid, bands.high, bars, style.rawValue])?.toArray()
            as? [Double] ?? []
    }
}

struct IntervalWave: View {
    @EnvironmentObject var state: AppState
    @StateObject private var motion = AudioMotion()
    @StateObject private var engine = WaveEngine()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var visible = true
    @AppStorage("interval.visualStyle") private var style: WaveStyle = .record

    var body: some View {
        let frozen = reduceMotion || dimmed
        let bars = 31
        Button {
            style = style.next
        } label: {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: frozen || !visible)) { timeline in
                let points = engine.points(
                    time: frozen ? 0 : timeline.date.timeIntervalSinceReferenceDate,
                    bands: frozen ? Bands() : motion.sample(state), bars: bars, style: style)
                Canvas { [style] context, size in
                    Self.draw(points, bars: bars, style: style, context: &context, size: size)
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换声音图形")
        .accessibilityValue(style.label)
        .help("当前为\(style.label)，点击切换到\(style.next.label)")
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)) { _ in
            visible = NSApp.occlusionState.contains(.visible)
        }
        .onChange(of: frozen || !visible, initial: true) { _, paused in motion.setActive(!paused) }
        .onDisappear { motion.setActive(false) }
    }

    static func draw(
        _ points: [Double], bars: Int, style: WaveStyle = .record, context: inout GraphicsContext, size: CGSize
    ) {
        if style != .record {
            var centered = context
            let scale = min(size.width / 455, size.height / 148)
            centered.translateBy(x: size.width / 2, y: size.height / 2)
            centered.scaleBy(x: scale, y: scale)
            if style == .rings {
                drawRings(points, context: &centered)
            } else {
                drawTrack(points, context: &centered)
            }
            return
        }
        guard bars > 1, points.count == 3 + 2 * bars, size.width > 0, size.height > 0 else { return }
        let x = size.width / 2
        let y = size.height / 2
        let radius = min(size.width * 0.12, size.height * 0.365)
        let inner = radius * 1.28
        let outer = x * 0.96
        let pitch = (outer - inner) / CGFloat(bars - 1)
        let shade = GraphicsContext.Shading.linearGradient(
            Gradient(stops: [
                .init(color: AppUI.ink.opacity(0.3), location: 0), .init(color: AppUI.ink, location: 0.25),
                .init(color: AppUI.ink, location: 0.75), .init(color: AppUI.ink.opacity(0.3), location: 1),
            ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        var levels = Path()
        for i in 0..<(2 * bars) {
            let offset = inner + CGFloat(i % bars) * pitch
            let column = i < bars ? x - offset : x + offset
            let length = points[i + 3] * radius
            levels.move(to: CGPoint(x: column, y: y - length))
            levels.addLine(to: CGPoint(x: column, y: y + length))
        }
        context.stroke(levels, with: shade, lineWidth: min(1.75, pitch * 0.35))
        func circle(_ r: CGFloat, dx: CGFloat = 0, dy: CGFloat = 0) -> Path {
            Path(ellipseIn: CGRect(x: x + dx - r, y: y + dy - r, width: r * 2, height: r * 2))
        }
        let rings = min(8, max(3, Int(radius / 6)))
        for i in 0..<rings {
            let r = radius * (1 - 0.58 * CGFloat(i) / CGFloat(rings - 1))
            context.stroke(circle(r), with: .color(AppUI.ink), lineWidth: 1.1)
        }
        context.fill(circle(radius * 0.28), with: .color(AppUI.ink))
        context.fill(circle(radius * 0.045), with: .color(AppUI.paper))
        let orbit = radius * 0.905
        context.fill(
            circle(radius * points[2], dx: orbit * cos(points[1]), dy: orbit * sin(points[1])),
            with: .color(AppUI.signal))
    }
    private static func drawRings(_ p: [Double], context: inout GraphicsContext) {
        guard p.count == 4 + 24 * 5 else { return }
        for i in stride(from: 4, to: p.count, by: 5) {
            let rx = p[i + 1]
            let ry = p[i + 2]
            var ring = context
            ring.translateBy(x: p[i], y: 0)
            ring.rotate(by: .radians(p[i + 3]))
            let ellipse = Path(ellipseIn: CGRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry))
            ring.stroke(ellipse, with: .color(AppUI.ink.opacity(p[i + 4])), lineWidth: 1.03)
        }
        drawDot(x: p[1], y: p[2], radius: p[3], context: &context)
    }

    private static func drawTrack(_ p: [Double], context: inout GraphicsContext) {
        guard p.count == 3 + 96 else { return }
        var before = Path()
        var after = Path()
        for (i, length) in p.dropFirst(3).enumerated() {
            let x = Double(i) / 95 * 445 - 222.5
            let top = CGPoint(x: x, y: -length)
            let bottom = CGPoint(x: x, y: length)
            if x < p[1] {
                before.move(to: top)
                before.addLine(to: bottom)
            } else {
                after.move(to: top)
                after.addLine(to: bottom)
            }
        }
        context.stroke(before, with: .color(AppUI.ink), lineWidth: 2.1)
        context.stroke(after, with: .color(AppUI.ink.opacity(0.33)), lineWidth: 2.1)
        let needle = Path(CGRect(x: p[1] - 0.8, y: -60, width: 1.6, height: 120))
        context.fill(needle, with: .color(AppUI.signal))
        drawDot(x: p[1], y: -60, radius: p[2], context: &context)
    }

    private static func drawDot(x: Double, y: Double, radius: Double, context: inout GraphicsContext) {
        let dot = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
        context.fill(dot, with: .color(AppUI.signal))
    }
}

struct StudioHeader<Action: View>: View {
    let page: StudioPage
    var targeted = false
    @ViewBuilder let action: () -> Action

    private var number: String {
        switch page {
        case .workbench: return "01  /  WORKBENCH"
        case .convert: return "02  /  CONVERT"
        case .separate: return "03  /  SEPARATE"
        case .clone: return "04  /  VOICE"
        case .environment: return "05  /  SYSTEM"
        case .resolve: return "06  /  RESOLVE"
        }
    }
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text(number).font(AppUI.mono).tracking(1.1).foregroundStyle(AppUI.dim)
                Text(targeted ? "松开以添加" : page == .workbench ? "音频工作台" : page == .resolve ? "达芬奇配音" : page.rawValue)
                    .font(.system(size: 32, weight: .medium))
                action().buttonStyle(StudioButton(kind: .primary, height: 36)).padding(.top, 4)
            }.frame(width: 186, alignment: .leading)
            IntervalWave().frame(maxWidth: 455).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 30).padding(.vertical, 9).frame(height: 166)
        .background(targeted ? AppUI.signal.opacity(0.09) : .clear)
    }
}
