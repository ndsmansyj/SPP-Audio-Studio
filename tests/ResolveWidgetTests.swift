import Foundation

@main struct ResolveWidgetTests {
    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let studio = URL(fileURLWithPath: CommandLine.arguments[1])
        let install = ResolveWidget(studio: studio, home: home)
        let panel = home.appendingPathComponent("Applications/SPP AUDIO.app")
        let legacy = install.menu.deletingLastPathComponent().appendingPathComponent("SPP AUDIO.py")
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            guard try condition() else { throw NSError(domain: message, code: 1) }
            print("PASS", message)
        }
        func refuses(_ label: String) throws {
            do { _ = try install.prepare() }
            catch { print("PASS", label); return }
            fatalError(label)
        }
        try check(!fm.fileExists(atPath: studio.appendingPathComponent("Contents/Helpers/SPP AUDIO.app").path), "no nested app")
        let readOnly = try studio.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly == true
        if readOnly {
            try refuses("do not register a read-only disk image")
            try check(!fm.fileExists(atPath: install.menu.path), "no dangling menu after eject")
            return
        }
        try check(try install.prepare() == .installed, "clean install")
        try check(!fm.fileExists(atPath: panel.path), "no second app installed")
        let script = try Data(contentsOf: install.menu)
        try check(install.menu.lastPathComponent == "Resolve Tools.py" &&
            String(decoding: script, as: UTF8.self).contains("spp-audio-studio://resolve"), "Studio deep link")
        try check(try install.prepare() == .ready, "reopen without update")
        let moved = ResolveWidget(studio: home.appendingPathComponent("中文 目录/Studio.app"), home: home)
        let movedDir = moved.studio.appendingPathComponent("Contents/Resources")
        try fm.createDirectory(at: movedDir, withIntermediateDirectories: true)
        try fm.copyItem(at: studio.appendingPathComponent("Contents/Resources/resolve"), to: movedDir.appendingPathComponent("resolve"))
        try check(try moved.prepare() == .installed, "update app after move")
        let link = home.appendingPathComponent("Library/Application Support/SPP Resolve Audio/studio-path.txt")
        try check(try String(contentsOf: link, encoding: .utf8) == moved.studio.path, "remember Unicode app location")
        try check(try install.prepare() == .installed, "return to original app")
        try fm.removeItem(at: install.menu)
        try Data("import subprocess\nfrom pathlib import Path\n\nsubprocess.run(['/usr/bin/open', str(Path.home() / 'Applications/SPP AUDIO.app')], check=True)\n".utf8).write(to: legacy)
        try check(try install.prepare() == .installed && !fm.fileExists(atPath: legacy.path), "migrate managed menu")
        try check(try Data(contentsOf: install.menu) == script, "repair missing menu")
        let custom = Data("custom".utf8)
        try custom.write(to: legacy)
        _ = try install.prepare()
        try check(try Data(contentsOf: legacy) == custom, "custom legacy menu intact")
        try custom.write(to: install.menu)
        try refuses("protect unknown menu")
        try check(try Data(contentsOf: install.menu) == custom, "custom script intact")
        try fm.removeItem(at: install.menu)
        try fm.createSymbolicLink(at: install.menu, withDestinationURL: home.appendingPathComponent("missing"))
        try refuses("protect broken symlink")
    }
}
