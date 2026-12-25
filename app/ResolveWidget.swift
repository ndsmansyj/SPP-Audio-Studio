import AppKit

/// The panel is a Studio view. Resolve only needs a user-level menu script.
struct ResolveWidget {
    let studio: URL
    let home: URL
    private let fm = FileManager.default
    enum Result { case installed, ready }
    var menu: URL {
        home.appendingPathComponent("Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility/Resolve Tools.py")
    }
    private var link: URL { home.appendingPathComponent("Library/Application Support/SPP Resolve Audio/studio-path.txt") }

    private func problem(_ text: String) -> NSError {
        NSError(domain: "SPP.Resolve", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private func exists(_ url: URL) throws -> Bool {
        if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw problem("检测到同名链接，已保留。请先检查 \(url.path)")
        }
        return fm.fileExists(atPath: url.path)
    }

    func prepare() throws -> Result {
        if studio.pathComponents.contains("AppTranslocation") ||
            (try? studio.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true {
            throw problem("请先把 SPP Audio Studio 拖到「应用程序」，从那里打开后再点「达芬奇」安装脚本。")
        }
        let resources = studio.appendingPathComponent("Contents/Resources/resolve")
        let script = try Data(contentsOf: resources.appendingPathComponent(menu.lastPathComponent))
        let hasMenu = try exists(menu)
        if hasMenu, (try? Data(contentsOf: menu)) != script {
            throw problem("达芬奇中有同名自定义脚本，已保留。请检查 \(menu.path)")
        }
        let host = Data(studio.path.utf8)
        let previous = try exists(link) ? Data(contentsOf: link) : nil
        let old = menu.deletingLastPathComponent().appendingPathComponent("SPP AUDIO.py")
        let legacy = Data("import subprocess\nfrom pathlib import Path\n\nsubprocess.run(['/usr/bin/open', str(Path.home() / 'Applications/SPP AUDIO.app')], check=True)\n".utf8)
        let migrate = (try? exists(old)) == true && (try? Data(contentsOf: old)) == legacy
        if hasMenu && previous == host && !migrate { return .ready }
        for url in [menu, link] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if !hasMenu { try script.write(to: menu, options: .withoutOverwriting) }
        do {
            if previous != host { try host.write(to: link, options: .atomic) }
        } catch {
            if !hasMenu, (try? Data(contentsOf: menu)) == script { try? fm.removeItem(at: menu) }
            throw error
        }
        if migrate { try fm.removeItem(at: old) }
        return .installed
    }
}
