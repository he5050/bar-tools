import AppKit

final class StatusBarController {
    private var statusItem: NSStatusItem?
    var onActivate: (() -> Void)?
    var onTidy: (() -> Void)?
    var onHover: (() -> Void)?
    var hoverEnabled: () -> Bool = { true }
    var hoverDelay: () -> TimeInterval = { 0.6 }
    var onToggleHover: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onSettings: (() -> Void)?
    var collapsedState: () -> Bool = { false }
    /// 快捷键文案由 AppDelegate 注入：改键后提示要跟着变，不能写死 ⌃⌥B
    var openShortcutText: () -> String = { "⌃⌥B" }
    var collapseShortcutText: () -> String = { "⌃⌥H" }
    /// 全局热键没注册成功（被别的 App 占用）时提示里要明说，不能装作可用
    private(set) var shortcutsHealthy = true

    private var hoverTimer: Timer?
    private var trackingArea: NSTrackingArea?

    /// 状态栏按钮的屏幕坐标，用于把面板贴在它下面
    var anchorRect: NSRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            // 菜单栏入口图标：与应用图标同源的 template 图形（横条 + 箭头）
            button.image = StatusBarGlyph.image()
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.target = self
            button.action = #selector(handleClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = tooltipText()

            let area = NSTrackingArea(
                rect: button.bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            button.addTrackingArea(area)
            trackingArea = area
        }
        statusItem = item
    }

    private func tooltipText() -> String {
        shortcutsHealthy
            ? "BarTools · \(openShortcutText()) 唤出"
            : "BarTools · 快捷键未生效（\(openShortcutText()) 被占用）"
    }

    func setShortcutsHealthy(_ healthy: Bool) {
        guard shortcutsHealthy != healthy else { return }
        shortcutsHealthy = healthy
        refreshShortcutHints()
    }

    /// 改完快捷键后刷新提示文案（tooltip + 右键菜单每次弹出时现算）
    func refreshShortcutHints() {
        statusItem?.button?.toolTip = tooltipText()
    }

    // NSTrackingArea 的 owner 回调发的是无参选择器 mouseEntered: / mouseExited:，
    // Swift 里 `mouseEntered(with:)` 会被导出成 mouseEnteredWithEvent: 导致 unrecognized selector 崩溃，
    // 所以这里显式指定 selector 名。
    @objc(mouseEntered:) func trackingAreaEntered(_ event: NSEvent) {
        hoverTimer?.invalidate()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: hoverDelay(), repeats: false) { [weak self] _ in
            guard let self, self.hoverEnabled() else { return }
            self.onHover?()
        }
    }

    @objc(mouseExited:) func trackingAreaExited(_ event: NSEvent) {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    @objc private func handleClick() {
        // 点击和"悬停展开"共用同一个图标：点完手指还停在图标上时，pending 的悬停计时器
        // 会在 0.6s 后把刚关掉的面板又拉起来（日志里就是 hide 之后一秒 show）
        hoverTimer?.invalidate()
        hoverTimer = nil
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else {
            onActivate?()
        }
    }

    private func showContextMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        menu.addItem(withTitle: "整理菜单栏", action: #selector(openTidy), keyEquivalent: "")
        let collapseTitle = (collapsedState() ? "展开菜单栏图标 " : "收起菜单栏图标 ")
            + (shortcutsHealthy ? collapseShortcutText() : "（快捷键未生效）")
        let collapseItem = NSMenuItem(
            title: collapseTitle,
            action: #selector(toggleCollapse),
            keyEquivalent: ""
        )
        menu.addItem(collapseItem)
        let hoverItem = NSMenuItem(
            title: hoverEnabled() ? "关闭悬停展开" : "开启悬停展开",
            action: #selector(toggleHoverOpen),
            keyEquivalent: ""
        )
        menu.addItem(hoverItem)
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 BarTools", action: #selector(quit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openTidy() {
        onTidy?()
    }

    @objc private func toggleHoverOpen() {
        onToggleHover?()
    }

    @objc private func toggleCollapse() {
        onToggleCollapse?()
    }

    @objc private func openSettings() {
        onSettings?()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
