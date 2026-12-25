import Foundation
import Combine

struct DiagnosticFailure: LocalizedError {
    let summary: String
    let detail: String
    var errorDescription: String? { summary }
}

// Drain both pipes while the subprocess is running. A verbose stderr must not
// block a worker writing JSON, or be parsed as part of a Resolve library.
private final class PipeReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.spp.audio-studio.pipe")
    private var data = Data()
    init(_ pipe: Pipe) {
        queue.async { self.data = pipe.fileHandleForReading.readDataToEndOfFile() }
    }
    func result() -> Data { queue.sync { data } }
}

extension Process {
    func capture(input: Data? = nil) throws -> (stdout: Data, stderr: String) {
        let out = Pipe(), err = Pipe()
        standardOutput = out
        standardError = err
        let stdin = input == nil ? nil : Pipe()
        if let stdin { standardInput = stdin }
        try run()
        let output = PipeReader(out), errors = PipeReader(err)
        if let input, let writer = stdin?.fileHandleForWriting {
            // A worker may exit before reading stdin. Prefer its error message.
            try? writer.write(contentsOf: input)
            try? writer.close()
        }
        waitUntilExit()
        return (output.result(), String(decoding: errors.result(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

final class DiagnosticLogger {
    static let shared = DiagnosticLogger()

    let directory: URL
    private let maxBytes = 2 * 1024 * 1024
    private let generations = 5
    private let queue = DispatchQueue(label: "com.spp.audio-studio.logger")

    private init() {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/SPP Audio Studio", isDirectory: true)
        directory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    // Apply again on export, including records written by earlier versions.
    private static let redactions: [(NSRegularExpression, String)] = [
        (#"(?i)(?:https?|file)://[^\s'"]+"#, "<URL>"),
        (#"(?i)\b(?:authorization|cookie|x-api-key)\s*:[^\r\n]*"#, "<credential>"),
        (#"(?i)\b(?:bearer\s+|(?:access_token|token|api[_-]?key|password)\s*=\s*)[^\s,;]+"#, "<credential>"),
        (#"(?i)[\w.+-]+@[\w.-]+\.[a-z]{2,}"#, "<email>"),
        (#"(?i)["']?(?:\b(?:text|ref[-_]text|transcript|prompt|project|draft|voice|title|note)|文案|参考音原话)["']?\s*[:=：]\s*[^\r\n]*"#, "<private>"),
        (#"(?i)--(?:text|ref-text|name|note)(?:\s+|=)[^\r\n]*"#, "<private>"),
        (#"(?i)(?:~?/)[^'"\r\n]*/ffmpeg(?=['"\r\n]|$)"#, "ffmpeg"),
        (#"(?:(?<![a-zA-Z0-9])~?/|/(?:Volumes|Users|private|var|tmp|opt)/)(?![\s/])[^\r\n]*?(?=:\s|：|\r|\n|$)"#, "<path>"),
        (#"(?i)\b(?:hf_|sk-|ghp_)[A-Za-z0-9_-]{12,}"#, "<credential>")
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    func sanitize(_ text: String, privateValues: [String] = []) -> String {
        var value = text.replacingOccurrences(of: #"\/"#, with: "/")
        for field in privateValues where !field.isEmpty {
            value = value.replacingOccurrences(of: field, with: "<private>")
            for part in field.split(whereSeparator: \.isNewline) where part.count >= 2 {
                value = value.replacingOccurrences(of: String(part), with: "<private>")
            }
        }
        for (regex, replacement) in Self.redactions {
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            value = regex.stringByReplacingMatches(in: value, range: range, withTemplate: replacement)
        }
        return value
    }

    @Published private(set) var latest = ""
    @Published private(set) var writeIssue = ""

    @discardableResult
    func failure(_ message: String, context: String, file: String = "app.log",
                 exit: Int32? = nil, privateValues: [String] = []) -> DiagnosticFailure {
        let safe = sanitize(message, privateValues: privateValues)
        let status = exit.map { " exit=\($0)" } ?? ""
        let detail = "[\(context)\(status)] \(safe)"
        append(file, detail)
        DispatchQueue.main.async { self.latest = detail }
        return DiagnosticFailure(summary: Self.friendlyErrorMessage(safe), detail: detail)
    }

    static func friendlyErrorMessage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "处理失败，请重试" }
        let lower = trimmed.lowercased()

        func matches(_ pattern: String) -> Bool {
            lower.range(of: pattern, options: .regularExpression) != nil
        }
        // Match the OS cause before a decoder's generic "Error opening" prefix.
        if lower.contains("read-only file system") || lower.contains("erofs") {
            return "目标位置只读，请选择可写入的输出目录"
        }
        if lower.contains("no space left on device") || lower.contains("enospc") {
            return "磁盘空间不足，请清理存储空间后重试"
        }
        if lower.contains("permission denied") || lower.contains("operation not permitted") {
            return "没有权限访问该文件或输出目录，请检查系统读写权限"
        }
        if lower.contains("out of memory") || lower.contains("cannot allocate memory") || (lower.contains("mps") && lower.contains("memory")) {
            return "内存不足，请关闭其他占用较大的程序或缩短音频后重试"
        }
        if matches(#"curl=(?:60|51|77)\b"#) || lower.contains("certificate verify failed") || lower.contains("ssl certificate") {
            return "下载证书验证失败，请检查系统时间、证书和网络设置"
        }
        if trimmed.contains("超时") || lower.contains("timed out") || matches(#"curl=28\b"#) {
            return "网络或处理超时，请检查网络连接或稍后重试"
        }
        if matches(#"curl=[67]\b"#) || lower.contains("could not resolve host") || lower.contains("failed to connect") || lower.contains("connection reset") {
            return "网络连接失败，请检查网络或在“模型与环境”中切换下载源"
        }
        if lower.contains("curl=0, size=") {
            return "下载文件大小与预期不符，文件可能不完整，请重新下载"
        }
        if lower.contains("checksum=") || lower.contains("checksum_mismatch") || lower.contains("sha256 mismatch") || lower.contains("sha-256 mismatch") {
            return "模型文件校验未通过（下载不完整），请重新点击下载"
        }
        if matches(#"no such file or directory:\s*['"]?(?:[^'"\n]*/)?ffmpeg['"]?(?:\s|$)"#)
            || matches(#"(?:ffmpeg(?: executable)?(?: is|:)? (?:not found|missing|unavailable)|missing ffmpeg|缺少\s*ffmpeg|ffmpeg\s*不可用)"#) {
            return "缺少 FFmpeg 解码组件，请在「模型与环境」安装或修复转写或人声分离运行环境"
        }
        if lower.contains("no such file or directory") || trimmed.contains("文件不存在") {
            return "找不到指定文件，文件可能已被移动或删除"
        }
        if lower.contains("format not recognised") {
            return "不支持该音频格式或文件已损坏，请确认文件完整或先转为 WAV / MP3 / FLAC"
        }
        if trimmed.contains("NCM") && (trimmed.contains("转换失败") || trimmed.contains("格式转换器")) {
            return "NCM 格式转换失败，请确认文件未损坏且内置转换器完整"
        }
        if trimmed.contains("音频解码失败") || trimmed.contains("M4A/AAC 解码失败") || lower.contains("invalid data found") {
            return "音频解码失败，文件可能已损坏或编码不受支持"
        }
        if lower.contains("error opening output") {
            return "无法打开输出文件，请检查输出位置和错误详情"
        }
        if lower.contains("error opening") || lower.contains("libsndfileerror") {
            return "无法打开文件，请检查文件位置和错误详情"
        }
        if trimmed.contains("Traceback (most recent call last)") || (trimmed.contains("\n") && trimmed.count > 100) {
            return "处理失败，可在「引擎与诊断」中复制最近错误"
        }
        return trimmed
    }

    func append(_ file: String, _ message: String) {
        queue.async {
            let url = self.directory.appendingPathComponent(file)
            self.rotateIfNeeded(url)
            let formatter = ISO8601DateFormatter()
            let line = "[\(formatter.string(from: Date()))] \(self.sanitize(message))\n"
            guard let data = line.data(using: .utf8) else { return }
            do {
                try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: url.path) {
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } else {
                    try data.write(to: url, options: .withoutOverwriting)
                }
            } catch {
                // Do not try to report a log failure through the same log.
                let reason = self.sanitize(error.localizedDescription)
                DispatchQueue.main.async { self.writeIssue = "日志写入失败（\(file)）· \(reason)" }
            }
        }
    }

    func tail(_ file: String, lines: Int = 20) -> [String] {
        let url = directory.appendingPathComponent(file)
        guard let data = queue.sync(execute: { try? Data(contentsOf: url) }) else { return [] }
        let records = data.split(separator: 10).suffix(lines)
        return records.map { sanitize(String(decoding: $0, as: UTF8.self)) }
    }

    private func rotateIfNeeded(_ url: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.intValue >= maxBytes else { return }
        for index in stride(from: generations - 1, through: 1, by: -1) {
            let src = URL(fileURLWithPath: url.path + ".\(index)")
            let dst = URL(fileURLWithPath: url.path + ".\(index + 1)")
            if FileManager.default.fileExists(atPath: src.path) {
                try? FileManager.default.removeItem(at: dst)
                try? FileManager.default.moveItem(at: src, to: dst)
            }
        }
        let first = URL(fileURLWithPath: url.path + ".1")
        try? FileManager.default.removeItem(at: first)
        try? FileManager.default.moveItem(at: url, to: first)
    }
}
