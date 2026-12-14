import AppKit
import ApplicationServices

enum StatusItemScanner {
    struct ScanResult {
        let items: [MenuBarItemInfo]
        let failedBundleIDs: Set<String>
    }
    /// 系统托管的图标（电池、Wi-Fi、输入法、Spotlight 等）无法被第三方重排，直接跳过。
    /// 按 bundle id 判，不要按进程名判——进程名会本地化，也有 `com.apple.campo`（进程名
    /// 就叫 "Siri"）这种身兼两角的，名字匹配必错。
    private static let systemOwnerBundleIDs: Set<String> = [
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.MenuBarAgent",
        "com.apple.TextInputMenuAgent",
        "com.apple.campo"
    ]
    /// 已经 AX 查询失败过的进程（按 pid 记）：只对「第一次露面就失败」的补扫，
    /// 按 bundleID 记会让 App 重启后永远不再补扫，所以要跟 pid 绑定。
    /// 由 `failuresLock` 保护——scan() 目前只在单一后台队列调用，但这个契约不该靠调用方保证
    private static var knownFailures: Set<Int32> = []
    private static let failuresLock = NSLock()

    /// 连续多少轮扫不到图标的进程（按 pid）：Finder、Chrome 这类常驻但没有菜单栏图标的
    /// 进程占大多数，稳定态下没必要每轮都花 AX 往返。连续 3 轮为空后降到每 4 轮扫一次，
    /// 一旦扫到图标（或进程重启换了 pid）立刻恢复每轮扫。
    private static var emptyStreak: [Int32: Int] = [:]
    private static let streakLock = NSLock()
    private static var scanRound = 0

    /// 通过辅助功能枚举当前菜单栏上的第三方图标及其屏幕位置
    static func scan() -> ScanResult {
        let myPID = ProcessInfo.processInfo.processIdentifier
        streakLock.lock()
        scanRound += 1
        let round = scanRound
        let streaks = emptyStreak
        streakLock.unlock()

        let candidates = NSWorkspace.shared.runningApplications.filter { running in
            let pid = running.processIdentifier
            // 只扫普通/GUI 进程，避免 helper、渲染进程把扫描拖死
            guard pid > 0, pid != myPID, running.activationPolicy != .prohibited else { return false }
            guard !systemOwnerBundleIDs.contains(running.bundleIdentifier ?? "") else { return false }
            // 已知没有图标的老面孔：每 4 轮才复查一次
            if let streak = streaks[pid], streak >= 3, round % 4 != 0 { return false }
            return true
        }

        // 每个 App 的 AX 查询互不相关，并发跑：20 个 App 从串行数秒压到几百毫秒
        var items: [MenuBarItemInfo] = []
        var failed: [NSRunningApplication] = []
        var failedBundleIDs: Set<String> = []
        var emptyPIDs: [Int32] = []
        var foundPIDs: [Int32] = []
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            let running = candidates[index]
            let result = scanApp(running, timeout: 0.25, attempts: 1)
            lock.lock()
            items.append(contentsOf: result.items)
            if result.items.isEmpty && !result.failed { emptyPIDs.append(running.processIdentifier) }
            if !result.items.isEmpty { foundPIDs.append(running.processIdentifier) }
            if result.failed, let bundleID = running.bundleIdentifier { failedBundleIDs.insert(bundleID) }
            // 只把"没有 Dock 图标、很可能是菜单栏 App"的失败项留到第二轮重试
            if result.failed, running.activationPolicy == .accessory { failed.append(running) }
            lock.unlock()
        }

        // 记账：连空轮数 +1；扫到图标的清零。进程退出的 pid 一并清掉，避免表无限增长
        streakLock.lock()
        for pid in foundPIDs { emptyStreak[pid] = 0 }
        for pid in emptyPIDs { emptyStreak[pid, default: 0] += 1 }
        let alive = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        emptyStreak = emptyStreak.filter { alive.contains($0.key) }
        streakLock.unlock()

        // 第二轮：只补扫「第一次露面的」失败项。刚启动 / 正忙的 App 会返回
        // kAXErrorCannotComplete(-25212)，一次失败就丢弃会让新加的菜单栏图标整条扫不到；
        // 而已经失败过的老进程不再重复补扫，稳定态下这一轮为空、零开销
        let freshFailures: [NSRunningApplication] = {
            failuresLock.lock()
            defer { failuresLock.unlock() }
            // 先取「第一次露面」的，再记账：顺序反了它们就都算老失败项了
            let fresh = failed.filter { !knownFailures.contains($0.processIdentifier) }
                .prefix(8)
                .map { $0 }
            knownFailures.formUnion(failed.map(\.processIdentifier))
            // 进程退出的旧 pid 要清掉，否则同一 App 重启后拿不到补扫机会
            knownFailures.formIntersection(alive)
            return fresh
        }()
        if !freshFailures.isEmpty {
            DispatchQueue.concurrentPerform(iterations: freshFailures.count) { index in
                let result = scanApp(freshFailures[index], timeout: 0.6, attempts: 2)
                lock.lock()
                items.append(contentsOf: result.items)
                lock.unlock()
            }
        }

        return ScanResult(items: items.sorted { $0.frame.minX < $1.frame.minX },
                          failedBundleIDs: failedBundleIDs)
    }

    /// 定向重扫单个进程：列表里某个图标这一轮没扫到时，先问它本人一次再决定删不删。
    /// 整轮扫描漏 2~3 个图标是常态（实测 items 会在 11~15 之间跳），只靠轮数容忍
    /// 会让格子闪、或者残留十几秒。
    static func scan(pid: Int32) -> [MenuBarItemInfo] {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return [] }
        return scanApp(app, timeout: 0.5, attempts: 2).items
    }

    /// 单个 App 的枚举；返回图标列表 + 是否 AX 查询失败
    private static func scanApp(_ running: NSRunningApplication, timeout: TimeInterval,
                                attempts: Int) -> (items: [MenuBarItemInfo], failed: Bool) {
        let pid = running.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, Float(timeout))
        guard let extras = extrasMenuBar(axApp, attempts: attempts) else { return ([], true) }

        let children = elements(attribute(extras, kAXChildrenAttribute as CFString))
        var items: [MenuBarItemInfo] = []
        // 同名图标（一个 App 多枚）按出现顺序编号；编号只在同一 pid 内递增
        var keyCounts: [String: Int] = [:]
        for child in children {
            guard let frame = frame(of: child), frame.width > 4, frame.height > 4 else { continue }
            let title = text(child, kAXTitleAttribute as CFString)
                ?? text(child, "AXDescription" as CFString)
                ?? running.localizedName
                ?? "未知图标"
            let key = stableKey(title)
            let ordinal = keyCounts[key, default: 0]
            keyCounts[key] = ordinal + 1
            items.append(MenuBarItemInfo(
                // 不能用 children 下标：一次漏扫会让后面图标的下标整体漂移，id 全变，
                // 面板就会"旧格子还在、新格子又淡入一份"。用 标题（去掉会变的数字）+ 同名序号
                id: "\(pid)-\(key)-\(ordinal)",
                pid: pid,
                appName: running.localizedName ?? "未知应用",
                title: title,
                frame: frame
            ))
        }
        return (items, false)
    }

    /// 标题里的数字是未读数（13 / 99+），会随消息变化；剥掉数字再当 id，避免角标一变就换 id
    private static func stableKey(_ title: String) -> String {
        let stripped = title.unicodeScalars.filter { !CharacterSet.decimalDigits.contains($0) }
        let raw = String(String.UnicodeScalarView(stripped))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "_")
        return raw.isEmpty ? "item" : String(raw.prefix(24))
    }

    /// AXExtrasMenuBar，失败时短暂退让重试（典型场景：App 刚启动，AX 服务尚未就绪）
    private static func extrasMenuBar(_ axApp: AXUIElement, attempts: Int) -> AXUIElement? {
        for attempt in 0..<attempts {
            if let extras = element(attribute(axApp, "AXExtrasMenuBar" as CFString)) { return extras }
            if attempt < attempts - 1 { usleep(150_000) }
        }
        return nil
    }

    // MARK: - AX helpers

    private static func attribute(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
        return value
    }

    private static func text(_ element: AXUIElement, _ name: CFString) -> String? {
        guard let raw = attribute(element, name) else { return nil }
        let value = raw as? String
        return (value?.isEmpty ?? true) ? nil : value
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func elements(_ value: CFTypeRef?) -> [AXUIElement] {
        guard let value, CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        let array: CFArray = unsafeBitCast(value, to: CFArray.self)
        var result: [AXUIElement] = []
        for index in 0..<CFArrayGetCount(array) {
            guard let raw = CFArrayGetValueAtIndex(array, index) else { continue }
            result.append(unsafeBitCast(raw, to: AXUIElement.self))
        }
        return result
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let origin = point(attribute(element, kAXPositionAttribute as CFString)),
              let size = size(attribute(element, kAXSizeAttribute as CFString)) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func point(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue: AXValue = unsafeBitCast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue: AXValue = unsafeBitCast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return size
    }
}
