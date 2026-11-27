import AppKit

enum AppCatalog {
    private static let roots: [String] = [
        "/Applications",
        "/Applications/Utilities",
        "/System/Applications",
        "/System/Applications/Utilities",
        NSHomeDirectory() + "/Applications"
    ]

    static func scan() -> [AppInfo] {
        var seen = Set<String>()
        var result: [AppInfo] = []

        for root in roots {
            guard let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: [.isApplicationKey],
                options: [.skipsPackageDescendants, .skipsHiddenFiles]
            ) else { continue }

            for case let url as URL in enumerator {
                guard url.pathExtension == "app" else { continue }
                let path = url.path
                // 跳过 App 包内部的嵌套 bundle（如 WeChatAppEx、Helper）
                guard !path.contains("/Contents/") else { continue }
                guard seen.insert(path).inserted else { continue }
                if let info = makeInfo(path: path) { result.append(info) }
            }
        }

        // 已运行但不在常规目录中的 App 也纳入
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy != .prohibited,
                  let path = app.bundleURL?.path,
                  seen.insert(path).inserted else { continue }
            if let info = makeInfo(path: path) { result.append(info) }
        }

        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func makeInfo(path: String) -> AppInfo? {
        guard let bundle = Bundle(path: path) else { return nil }
        guard bundle.bundleIdentifier != nil else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let key = searchKey(for: name)
        return AppInfo(path: path, name: name, bundleID: bundle.bundleIdentifier ?? "", searchKey: key)
    }

    /// 中文名转拼音首字母 + 全拼，用于输入 "wx" 命中 "微信"
    static func searchKey(for text: String) -> String {
        var plain = text.lowercased()
        if let converted = pinyin(text) {
            plain += " \(converted.initials) \(converted.full)"
        }
        return plain
    }

    static func pinyin(_ text: String) -> (initials: String, full: String)? {
        guard text.unicodeScalars.contains(where: { $0.value > 0x2E80 }) else { return nil }
        let mutable = NSMutableString(string: text) as CFMutableString
        guard CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false) else { return nil }
        _ = CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = (mutable as String).lowercased()
        let syllables = latin.split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
        let full = syllables.joined()
        let initials = syllables.compactMap { $0.first }.map(String.init).joined()
        return (initials, full)
    }
}

final class IconCache {
    static let shared = IconCache()
    private var cache: [String: NSImage] = [:]
    private let lock = NSLock()

    func icon(path: String) -> NSImage {
        lock.lock()
        if let cached = cache[path] { lock.unlock(); return cached }
        lock.unlock()

        let source = NSWorkspace.shared.icon(forFile: path)
        let resized = Self.resize(source, to: 64)
        lock.lock()
        cache[path] = resized
        lock.unlock()
        return resized
    }

    /// pid → 缓存键的兜底队列，只为没有 bundle 的辅助进程准备；按插入序淘汰，避免无限增长
    private var pidKeys: [String] = []
    private static let pidCacheLimit = 24

    func icon(pid: Int32) -> NSImage {
        // 同一 App 的图标跟 pid 无关：先落到 bundle 路径上复用，
        // 否则 App 每重启一次就多留一份 64px 位图，缓存只增不减
        if let app = NSRunningApplication(processIdentifier: pid), let url = app.bundleURL {
            return icon(path: url.path)
        }

        let key = "pid:\(pid)"
        lock.lock()
        if let cached = cache[key] { lock.unlock(); return cached }
        lock.unlock()

        let source = NSRunningApplication(processIdentifier: pid)?.icon
            ?? NSWorkspace.shared.icon(for: .application)
        let resized = Self.resize(source, to: 64)
        lock.lock()
        cache[key] = resized
        pidKeys.append(key)
        if pidKeys.count > Self.pidCacheLimit {
            let evicted = pidKeys.removeFirst()
            cache[evicted] = nil
        }
        lock.unlock()
        return resized
    }

    private static func resize(_ image: NSImage, to size: CGFloat) -> NSImage {
        let target = NSImage(size: NSSize(width: size, height: size))
        target.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(
            in: NSRect(x: 0, y: 0, width: size, height: size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1
        )
        target.unlockFocus()
        return target
    }
}
