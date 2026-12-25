import SwiftUI
import Sparkle
import Combine

@MainActor
final class StudioUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var available = false
    @Published private(set) var automatic = false
    @Published private(set) var waiting = false
    private weak var state: AppState?
    private weak var resolve: ResolveModel?
    private var controller: SPUStandardUpdaterController?

    func start(state: AppState, resolve: ResolveModel) {
        self.state = state
        self.resolve = resolve
        guard controller == nil, Bundle.main.bundleIdentifier == "com.spp.audio-studio" else { return }
        let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        controller = driver
        driver.startUpdater()
        driver.updater.publisher(for: \.canCheckForUpdates).assign(to: &$available)
        driver.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
    }

    func setAutomatic(_ value: Bool) { controller?.updater.automaticallyChecksForUpdates = value }
    func check() { controller?.checkForUpdates(nil) }

    static func hasWork(_ state: AppState, _ resolve: ResolveModel) -> Bool {
        state.componentBusy || state.voiceBusy ||
        state.tasks.contains { ["等待中", "处理中"].contains($0.status) } ||
        !resolve.busy.isEmpty || !resolve.generating.isEmpty ||
        !resolve.processing.isEmpty || resolve.transcribing
    }

    // CLI and HTTP audio jobs hold the same advisory lock as the GUI worker.
    private var workerBusy: Bool {
        let lock = NSHomeDirectory() + "/Library/Application Support/SPP Audio Studio/Runtime/task.lock"
        let fd = open(lock, O_RDONLY)
        guard fd >= 0 else { return errno != ENOENT }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0
    }

    private var needsDelay: Bool {
        if let state, let resolve, Self.hasWork(state, resolve) { return true }
        return workerBusy || NSApp.windows.contains { $0.title == "SPP Audio Studio" && $0.attachedSheet != nil }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard needsDelay else { return false }
        waiting = true
        Task { @MainActor in
            while needsDelay { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            waiting = false
            installHandler()
        }
        return true
    }
}

struct UpdatePanel: View {
    @EnvironmentObject var updates: StudioUpdates
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("软件更新").font(AppUI.sectionTitle)
                let info = Bundle.main.infoDictionary
                Text("\(info?["CFBundleShortVersionString"] as? String ?? "")（\(info?["CFBundleVersion"] as? String ?? "")）")
                    .font(AppUI.caption).foregroundStyle(.secondary)
                Spacer()
                Button("检查更新…") { updates.check() }
                    .buttonStyle(StudioButton(kind: .dark)).disabled(!updates.available)
            }
            Toggle("每天自动检查更新", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                .toggleStyle(.checkbox)
            Text(updates.waiting ? "任务结束或关闭弹窗后将自动重启，请先保存文案。" :
                "从 GitHub 下载并验证签名。确认安装后原位替换并重启，模型、模板和历史记录会保留。")
                .font(AppUI.caption).foregroundStyle(.secondary)
        }.padding(16).overlay(Rectangle().strokeBorder(AppUI.line))
    }
}
