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
            self?.settings.show()
        }
        // 面板页脚右下角的齿轮也走这里：一个入口，两处触发
        NotificationCenter.default.addObserver(
            forName: .barToolsOpenSettings, object: nil, queue: .main
        ) { [weak self] _ in
            self?.settings.show()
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
            self.panel.show(anchor: self.statusBar.anchorRect)
        }
        statusBar.install()

        // ⌘, 打开设置（LSUIElement 没有应用菜单，菜单快捷键只在弹出时生效，这里本地监听兜底）
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.modifierFlags.contains(.command), event.keyCode == 43 {
                self?.settings.show()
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

        // 应用启动 / 退出都增量扫一次菜单栏：新装的 App 一跑起来就出现在面板里，
        // 退出后图标也立刻从面板消失（不用等下次打开面板才刷新）
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                self?.scheduleMenuBarRescan()
            }
        }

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

        if ProcessInfo.processInfo.arguments.contains("--settings") {
            settings.show()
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
        // 自己的窗口已经在前台（比如设置页）就不该再弹面板：
        // 打开设置会让 App 激活一次，早先这里会把刚收起来的面板又拉回来
        guard !NSApp.windows.contains(where: { $0.isVisible }) else { return }
        lastReveal = Date()
        if panel.isVisible == false {
            panel.show(anchor: statusBar.anchorRect)
        }
    }

    /// 按当前 Store 里保存的绑定注册两组全局热键；设置里改完快捷键后重新调用
    private func reregisterHotKeys(userInitiated: Bool = false) {
        let statusOpen = hotKey.register(Store.shared.openPanelBinding) { [weak self] in
            self?.panel.toggle(anchor: nil)
        }
        let statusToggle = collapseKey.register(Store.shared.toggleMenuBarBinding) {
            Store.shared.toggleMenuBar()
        }
        // 被其他进程占用时给出提示；启动阶段不打扰，只在用户主动改键后提示
        if userInitiated, (statusOpen != noErr || statusToggle != noErr) {
            Store.shared.showToast("该快捷键已被占用，请换一组")
        }
    }

    /// 一批应用同时启动时只扫一次：去抖 1.2 秒，且不会和 open 面板时的刷新互相触发
    private var launchRescanWork: DispatchWorkItem?
    private func scheduleMenuBarRescan() {
        launchRescanWork?.cancel()
        let work = DispatchWorkItem { Store.shared.scanMenuBar() }
        launchRescanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// 正在常驻的另一个同 bundle 进程（没有就返回 nil）
    private func otherInstance() -> NSRunningApplication? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID)
            .first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Store.shared.persist()
    }
}
