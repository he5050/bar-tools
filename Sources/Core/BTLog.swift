import Foundation

/// 轻量文件日志，落在 Application Support/BarTools/debug.log（/tmp 重启即清空，不适合事后排查）
enum BTLog {
    /// 日志文件路径，供设置窗口「在访达中显示 / 导出」使用
    static var logFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("BarTools", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("debug.log")
    }

    /// 超过该体积（512KB）时只保留后半段，避免日志无限增长
    private static let maxSize: UInt64 = 512 * 1024

    fileprivate static func rotateIfNeeded() {
        let url = logFileURL
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              UInt64(size) > maxSize else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let keep = String(text.suffix(text.count / 2))
        try? keep.data(using: .utf8)?.write(to: url)
    }
}

func btlog(_ text: String) {
    let url = BTLog.logFileURL
    BTLog.rotateIfNeeded()
    let line = "[\(Date())] \(text)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: url)
    }
}
