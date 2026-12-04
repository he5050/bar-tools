import Foundation

/// 轻量文件日志，落在 Application Support/BarTools/debug.log（/tmp 重启即清空，不适合事后排查）
///
/// 写入全部丢到一条串行队列上：btlog 既被主线程（扫描发布、面板事件）调用，也被
/// 后台扫描队列调用，之前多线程各自开句柄直接写，行会交错甚至丢；而且每行都要
/// `resourceValues` + 开/关文件，等于把同步 IO 压在调用方线程上。
enum BTLog {
    /// 日志文件路径，供设置窗口「在访达中显示 / 导出」使用
    static var logFileURL: URL {
        directory.appendingPathComponent("debug.log")
    }

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("BarTools", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 超过该体积（512KB）时整体轮转到 debug.log.1，新文件从零开始
    private static let maxSize: UInt64 = 512 * 1024
    private static let queue = DispatchQueue(label: "bartools.log", qos: .utility)

    // 以下三个只在 queue 上访问
    private static var handle: FileHandle?
    private static var written: UInt64 = 0

    static func write(_ line: String) {
        queue.async { append(line) }
    }

    private static func append(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        if handle == nil { openHandle() }
        if written + UInt64(data.count) > maxSize {
            rotate()
            openHandle()
        }
        handle?.seekToEndOfFile()
        handle?.write(data)
        written += UInt64(data.count)
    }

    private static func openHandle() {
        let url = logFileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        written = UInt64(size)
    }

    private static func rotate() {
        try? handle?.close()
        handle = nil
        let url = logFileURL
        let retired = directory.appendingPathComponent("debug.log.1")
        try? FileManager.default.removeItem(at: retired)
        try? FileManager.default.moveItem(at: url, to: retired)
    }
}

func btlog(_ text: String) {
    // 时间戳在调用线程取：异步落盘只延迟写盘，不改变事件发生的先后
    BTLog.write("[\(Date())] \(text)\n")
}
