import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 已在后台常驻时，新进程通过分布式通知请它把面板拉出来
    static let showPanelRequest = Notification.Name("com.tools.bartools.showPanel")
    private var statusBar: StatusBarController!
    private var panel: PanelController!
    private var settings: SettingsController!
    private let hotKey = HotKeyManager()
    private let collapseKey = HotKeyManager()

    private var hasFinishedLaunching = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 已经有一个在常驻：把"打开面板"的请求转给它，然后自己退出，不抢它的进程
        if let existing = otherInstance() {
            DistributedNotificationCenter.default().post(name: Self.showPanelRequest, object: nil)
            usleep(300_000)
            _ = existing
            exit(0)
        }
        Store.shared.bootstrap()

        panel = PanelController(store: .shared)
        settings = SettingsController(store: .shared)
        settings.onHotKeysChanged = { [weak self] in self?.reregisterHotKeys(userInitiated: true) }

        statusBar = StatusBarController()
        statusBar.onActivate = { [weak self] in
            self?.panel.toggle(anchor: self?.statusBar.anchorRect)
        }
        statusBar.onSettings = { [weak self] in
            self?.showSettings()
        }
        // 面板页脚右下角的齿轮也走这里：一个入口，两处触发
        NotificationCenter.default.addObserver(
            forName: .barToolsOpenSettings, object: nil, queue: .main
        ) { [weak self] _ in
            self?.showSettings()
        }
        statusBar.onTidy = { [weak self] in
            self?.panel.show(anchor: self?.statusBar.anchorRect)
            self?.panel.showTidy()
        }
        statusBar.hoverEnabled = { Store.shared.hoverOpen }
        statusBar.hoverDelay = { Store.shared.hoverDelay }
        statusBar.onToggleHover = { Store.shared.hoverOpen.toggle() }
        statusBar.onHover = { [weak self] in
            guard let self, self.panel.isVisible == false else { return }
            // 悬停打开不激活 App：否则会抢走你正在别处输入的焦点，而且非激活面板
            // 拿 key 失败会被系统收回，面板刚出现就自己关掉
            self.panel.show(anchor: self.statusBar.anchorRect, activateApp: false)
        }
        statusBar.openShortcutText = { ShortcutString.string(Store.shared.openPanelBinding) }
        statusBar.collapseShortcutText = { ShortcutString.string(Store.shared.toggleMenuBarBinding) }
        statusBar.install()

        // ⌘, 打开设置（LSUIElement 没有应用菜单，菜单快捷键只在弹出时生效，这里本地监听兜底）
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.modifierFlags.contains(.command), event.keyCode == 43 {
                self?.showSettings()
                return nil
            }
            return event
        }

        reregisterHotKeys()

        DistributedNotificationCenter.default().addObserver(
            forName: Self.showPanelRequest, object: nil, queue: .main
        ) { [weak self] _ in
            btlog("show request received")
            self?.revealPanel()
        }

        statusBar.collapsedState = { Store.shared.menuBarCollapsed }
        statusBar.onToggleCollapse = { Store.shared.toggleMenuBar() }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            Store.shared.refreshCatalog()
        }

        // App 启停的监听统一放在 Store 里（自己盯运行中的 App 集合）：
        // NSWorkspace 的 didLaunch/didTerminate 通知在本机实测收不到，别再挂一遍

        if ProcessInfo.processInfo.arguments.contains("--prefill") {
            Store.shared.debugPrefillShelf()
        }

        // 用户双击启动（没有 --agent）时不像后台常驻那样静默，直接把面板拉出来
        let args = ProcessInfo.processInfo.arguments
        btlog("launch args=\(args)")
        if !args.contains("--agent"), !args.contains("--show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.panel.show(anchor: self?.statusBar.anchorRect)
            }
        }

        // 调试用：带 --show 启动时直接展开面板
        if ProcessInfo.processInfo.arguments.contains("--show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.panel.show(anchor: self?.statusBar.anchorRect)
                if ProcessInfo.processInfo.arguments.contains("--tidy") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.panel.showTidy() }
                }
            }
        }

        hasFinishedLaunching = true

        // 启动后先把菜单栏扫一遍：等用户第一次点开面板时数据已经备好，
        // 不会先空着一块板、过一秒图标才蹦出来
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            Store.shared.scanMenuBar()
        }

        if ProcessInfo.processInfo.arguments.contains("--settings") {
            showSettings()
        }
    }

    /// 已经在后台常驻时，用户再双击应用图标（Finder / 启动台）就直接把面板拉出来
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        btlog("reopen event")
        revealPanel()
        return true
    }

    /// 后台常驻的 App 没有窗口，Finder / 启动台"打开"它时只会发一次激活事件
    func applicationDidBecomeActive(_ notification: Notification) {
        guard hasFinishedLaunching else { return }
        btlog("become active")
        revealPanel()
    }

    /// reopen 和 becomeActive 常常在几十毫秒内接连到达，统一去抖，
    /// 否则一次"打开"会把面板建两遍、菜单栏也扫两遍
    private var lastReveal = Date.distantPast
    private func revealPanel() {
        guard Date().timeIntervalSince(lastReveal) > 0.6 else { return }
        // 用户刚点状态栏图标把面板收起来，这一次激活事件不该再把它弹回来
        // （否则表现就是"点一下关了又自己出来"，日志里同一秒 hide + show）
        if panel.isRevealSuppressed {
            btlog("reveal suppressed")
            return
        }
        // 自己的窗口已经在前台（比如设置页）就不该再弹面板：
        // 打开设置会让 App 激活一次，早先这里会把刚收起来的面板又拉回来。
        // 注意要排除状态栏窗口：NSStatusBarWindow 一直 isVisible=true，AppKit 内部还
        // 不止一个（实测同进程 5 个），用它判断"有没有窗口挡着"会让双击图标永远不弹面板
        let blocked = NSApp.windows.contains { window in
            guard window.isVisible, window !== panel.window else { return false }
            return NSStringFromClass(type(of: window)) != "NSStatusBarWindow"
        }
        btlog("reveal blocked=\(blocked)")
        guard !blocked else { return }
        lastReveal = Date()
        if panel.isVisible == false {
            panel.show(anchor: statusBar.anchorRect)
        }
    }

    /// 上一次真正注册成功的绑定：新键被别的进程占用时要能退回去
    private var appliedOpen: KeyBinding?
    private var appliedToggle: KeyBinding?

    /// 按当前 Store 里保存的绑定注册两组全局热键；设置里改完快捷键后重新调用
    /// 设置窗口是普通窗口，会和已经打开的面板叠在一起（窄屏上还会压住右侧控件）；
    /// 打开设置前先把面板收掉，避免两个窗口互相遮挡
    private func showSettings() {
        panel?.hide(reason: "settings")
        settings.show()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func reregisterHotKeys(userInitiated: Bool = false) {
        let openBinding = Store.shared.openPanelBinding
        let toggleBinding = Store.shared.toggleMenuBarBinding
        guard openBinding.isSafeGlobal, toggleBinding.isSafeGlobal else {
            hotKey.unregister()
            collapseKey.unregister()
            statusBar?.setShortcutsHealthy(false)
            Store.shared.showToast("快捷键需要带 ⌃ 或 ⌥，已停用不安全的组合")
            return
        }
        let statusOpen = registerOpen(openBinding)
        let statusToggle = registerToggle(toggleBinding)
        guard statusOpen == noErr, statusToggle == noErr else {
            // 注册失败：设置里却已经显示新组合，等于"看着有、按了没反应"。
            // 回滚到上一次生效的组合，并把界面上显示的值一起退回去
            if let goodOpen = appliedOpen, let goodToggle = appliedToggle {
                Store.shared.openPanelBinding = goodOpen
                Store.shared.toggleMenuBarBinding = goodToggle
                _ = registerOpen(goodOpen)
                _ = registerToggle(goodToggle)
                settings.applyHotKeyBindings(open: goodOpen, toggle: goodToggle)
                statusBar?.setShortcutsHealthy(true)
            } else {
                // 首次启动就失败：没有历史组合可退。两组都撤掉，别留"一半能用"，
                // 同时把提示改成"快捷键未生效"，并在启动时说明一次
                hotKey.unregister()
                collapseKey.unregister()
                statusBar?.setShortcutsHealthy(false)
                if !userInitiated {
                    Store.shared.showToast("全局快捷键未生效：已被其他 App 占用，请在设置里换一组")
                }
            }
            btlog("hotkey register failed open=\(statusOpen) toggle=\(statusToggle) reverted=\(appliedOpen != nil)")
            if userInitiated { Store.shared.showToast("该快捷键已被占用，请换一组") }
            return
        }
        appliedOpen = openBinding
        appliedToggle = toggleBinding
        statusBar?.setShortcutsHealthy(true)
        // 提示文案跟着实际键位走（tooltip / 右键菜单）
        statusBar?.refreshShortcutHints()
    }

    @discardableResult
    private func registerOpen(_ binding: KeyBinding) -> OSStatus {
        hotKey.register(binding) { [weak self] in
            // 热键和点图标是同一个入口：也要贴在状态栏图标下方，别落到"上次位置"
            self?.panel.toggle(anchor: self?.statusBar.anchorRect)
        }
    }

    @discardableResult
    private func registerToggle(_ binding: KeyBinding) -> OSStatus {
        collapseKey.register(binding) {
            Store.shared.toggleMenuBar()
        }
    }

    /// 正在常驻的另一个同 bundle 进程（没有就返回 nil）
    private func otherInstance() -> NSRunningApplication? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID)
            .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MenuBarHider.shared.expand()
        Store.shared.persist()
    }
}
