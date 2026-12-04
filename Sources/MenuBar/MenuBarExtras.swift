import AppKit

/// 面板里代表系统 agent 菜单项的条目定义。
struct MenuBarExtra {
    let index: Int          // 面板内保留索引，不参与 MenuBarHider 白名单
    let name: String
    let symbol: String
    let domain: String
    let key: String
    /// 该键取什么值时图标是「隐藏」的
    let hiddenValue: Bool
    /// 改完偏好后需要重启哪些 agent 才会重绘
    let agents: [String]
}

/// 一些菜单栏图标不归 `MenuBarClientCore` 白名单管（实测剔除索引、剔除 bundle 都无效），
/// 但它们各自认自己的偏好域键，等价于系统设置里的同名开关。这里统一登记。
enum MenuBarExtras {
    static let all: [MenuBarExtra] = [
        MenuBarExtra(index: 100, name: "输入法", symbol: "keyboard",
                     domain: "com.apple.TextInputMenu", key: "visible", hiddenValue: false,
                     agents: ["com.apple.TextInputMenuAgent"]),
        MenuBarExtra(index: 101, name: "聚焦", symbol: "magnifyingglass",
                     domain: "com.apple.Spotlight", key: "MenuItemHidden", hiddenValue: true,
                     agents: ["com.apple.systemuiserver"])
    ]

    static let indices: Set<Int> = Set(all.map(\.index))

    static func extra(for index: Int) -> MenuBarExtra? {
        all.first { $0.index == index }
    }

    /// 当前是否处于「隐藏」
    static func isHidden(_ extra: MenuBarExtra) -> Bool {
        guard let value = CFPreferencesCopyAppValue(extra.key as CFString, extra.domain as CFString) else {
            return false
        }
        let flag = (value as? Bool) ?? ((value as? NSNumber)?.boolValue ?? false)
        return flag == extra.hiddenValue
    }

    /// 序列化写入，避免连点时两条 `defaults write` 互相覆盖
    private static let queue = DispatchQueue(label: "bartools.menubarextras", qos: .userInitiated)
    /// 已下发但可能还没落盘的目标状态：用于连点时的去重，避免每次读 cfprefsd 缓存
    private static var pending: [Int: Bool] = [:]
    private static let pendingLock = NSLock()

    private static func pendingValue(_ index: Int) -> Bool? {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        return pending[index]
    }

    private static func setPending(_ index: Int, _ value: Bool?) {
        pendingLock.lock()
        pending[index] = value
        pendingLock.unlock()
    }

    /// 该条目是否有一个还没落盘的写入：外部状态对齐要跳过它，否则会读到旧值
    static func hasPending(_ index: Int) -> Bool {
        pendingValue(index) != nil
    }

    /// 让每个条目的系统开关与面板状态对齐；只对真正需要变化的条目动手。
    /// 子进程一律丢到后台队列：`Process.waitUntilExit` 在主线程会卡住首帧（实测 20–60ms）。
    static func apply(hidden: Set<Int>) {
        var writes: [(MenuBarExtra, Bool)] = []
        var agents = Set<String>()
        for extra in all {
            let want = hidden.contains(extra.index)
            let current = pendingValue(extra.index) ?? isHidden(extra)
            guard current != want else { continue }
            setPending(extra.index, want)
            writes.append((extra, want))
            agents.formUnion(extra.agents)
        }
        guard !writes.isEmpty else { return }
        queue.async {
            for (extra, want) in writes { write(extra, hidden: want) }
            // 同一轮里多个条目共用 agent 时只重启一次
            for bundle in agents { restart(bundle) }
            // 落盘 + agent 重启之后再释放 pending，期间的对齐逻辑会跳过这一项
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                for (extra, want) in writes where pendingValue(extra.index) == want {
                    setPending(extra.index, nil)
                }
            }
        }
    }

    /// 写别人家的偏好域必须走 `defaults`：进程内 CFPreferences 会被 cfprefsd 忽略
    private static func write(_ extra: MenuBarExtra, hidden: Bool) {
        let value = hidden ? extra.hiddenValue : !extra.hiddenValue
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        task.arguments = ["write", extra.domain, extra.key, "-bool", value ? "true" : "false"]
        try? task.run()
        task.waitUntilExit()
    }

    /// 注意：不要用 `killall 小写名`——macOS 的 killall 区分大小写，会静默失败。
    private static func restart(_ bundle: String) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        for app in running where !app.terminate() {
            app.forceTerminate()
        }
    }
}
