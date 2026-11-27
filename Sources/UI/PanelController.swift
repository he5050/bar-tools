import AppKit

extension Notification.Name {
    static let barToolsPanelWillShow = Notification.Name("BarToolsPanelWillShow")
    static let barToolsRequestClose = Notification.Name("BarToolsRequestClose")
    static let barToolsOpenSettings = Notification.Name("BarToolsOpenSettings")
}

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class PanelController: NSObject, NSWindowDelegate {
    private let store: Store
    private var panel: KeyablePanel?
    private var panelView: PanelView?
    private var keyMonitor: Any?
    private let sticky: Bool = ProcessInfo.processInfo.arguments.contains("--sticky")

    init(store: Store) {
        self.store = store
        super.init()
        _ = ensurePanel()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.keyCode == 53 { // Esc
                self.hide()
                return nil
            }
            return event
        }

        NotificationCenter.default.addObserver(
            forName: .barToolsRequestClose,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hide()
        }

        // 外接屏拔出 / 分辨率变化后，校验面板仍落在可见区内
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.validateFrameOnScreen()
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    // MARK: - Panel

    private func ensurePanel() -> KeyablePanel {
        if let panel { return panel }

        let contentRect = NSRect(x: 0, y: 0, width: Theme.width, height: Theme.height)
        let panel = KeyablePanel(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.delegate = self

        let effect = NSVisualEffectView(frame: contentRect)
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Theme.panelRadius
        effect.layer?.masksToBounds = true
        effect.autoresizingMask = [.width, .height]

        let tint = TintView(frame: effect.bounds)
        tint.autoresizingMask = [.width, .height]
        effect.addSubview(tint)

        let view = PanelView(store: store)
        view.onHeightChange = { [weak self] height in self?.resize(to: height) }
        // init 里的首次高度计算早于回调装配，这里补发一次，避免面板沿用上一次的旧高度
        view.onHeightChange?(view.desiredHeight)
        view.frame = effect.bounds
        view.autoresizingMask = [.width, .height]
        effect.addSubview(view)

        panel.contentView = effect
        self.panel = panel
        self.panelView = view
        return panel
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    // MARK: - Show / hide

    func toggle(anchor: NSRect?) {
        let panel = ensurePanel()
        if panel.isVisible {
            hide()
        } else {
            show(anchor: anchor)
        }
    }

    func show(anchor rawAnchor: NSRect?) {
        let panel = ensurePanel()
        // 已在显示：只前置，不重算位置，避免重复打开时面板跳位
        if panel.isVisible {
            panel.orderFrontRegardless()
            return
        }

        let size = NSSize(width: Theme.width, height: panelView?.desiredHeight ?? Theme.height)
        let anchor = validAnchor(rawAnchor)

        let frame: NSRect
        if let anchor {
            // 贴在状态栏按钮下方：水平对齐按钮中心，顶部压到菜单栏下沿
            let visible = screenContaining(anchor).visibleFrame
            var x = anchor.midX - size.width / 2
            x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
            let y = visible.maxY - size.height - 8
            frame = clamped(NSRect(x: x, y: y, width: size.width, height: size.height), to: visible)
        } else if let remembered = rememberedFrame, let (_, visible) = validScreen(for: remembered) {
            var r = remembered
            r.size = size
            frame = clamped(r, to: visible)
        } else {
            // 没有可信锚点时贴右上角：菜单栏工具的默认落点不该飘到屏幕中间或左上角
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let x = visible.maxX - size.width - 8
            let y = visible.maxY - size.height - 8
            frame = clamped(NSRect(x: x, y: y, width: size.width, height: size.height), to: visible)
        }

        panel.setFrame(frame, display: true)
        rememberedFrame = panel.frame
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        // 后台常驻的 App 抢不到激活时，至少保证面板浮在最前面
        if !NSApp.isActive { panel.orderFrontRegardless() }
        btlog("panel.show frame=\(panel.frame) anchor=\(anchor.map { "\($0)" } ?? "nil") visible=\(panel.isVisible) active=\(NSApp.isActive)")

        panelView?.showMode(.tidy)   // 单页面板：打开即是分区板
        store.scanMenuBarIfStale(1)  // 打开面板就要看到「此刻真实的菜单栏」，闸门压到 1s
        startMenuBarRefresh()
        NotificationCenter.default.post(name: .barToolsPanelWillShow, object: nil)
    }

    /// 状态栏按钮的屏幕矩形必须真的落在某块屏幕的菜单栏条带里才可信。
    /// 启动瞬间 NSStatusItem 还没完成布局，可能给出贴着原点的小矩形，
    /// 用它算水平中心就会把面板甩到屏幕最左边（表现就是"跑到左上角"）。
    private func validAnchor(_ rect: NSRect?) -> NSRect? {
        guard let rect, rect.width > 4, rect.height > 4 else { return nil }
        let point = NSPoint(x: rect.midX, y: rect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return nil }
        guard rect.minY >= screen.visibleFrame.maxY - 2, rect.maxY <= screen.frame.maxY + 2 else { return nil }
        return rect
    }

    private func resize(to height: CGFloat) {
        guard let panel else { return }
        var frame = panel.frame
        guard abs(frame.height - height) > 0.5 else { return }
        let top = frame.maxY
        frame.size.height = height
        frame.origin.y = top - height
        panel.setFrame(frame, display: true, animate: panel.isVisible)
    }

    func showTidy() {
        panelView?.showMode(.tidy)
    }

    func hide() {
        btlog("panel.hide")
        stopMenuBarRefresh()
        panel?.orderOut(nil)
    }

    // MARK: - 面板可见期间的增量刷新

    private var refreshTimer: Timer?

    /// 面板开着的时候每 2.5s 增量扫一次：在别的 App 设置里刚开启的菜单栏图标，
    /// 不用关掉面板重开就能进来（扫描内部有防重入与时间闸）
    private var refreshTick = 0
    private var lastRevisionSeen = -1

    private func startMenuBarRefresh() {
        guard refreshTimer == nil else { return }
        refreshTick = 0
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.refreshTick += 1
            // 上一轮结果没变就隔一轮再扫（2.5s → 5s）；一变立刻回到密集扫描
            let idle = self.store.menuBarRevision == self.lastRevisionSeen
            if idle && self.refreshTick % 2 == 1 { return }
            self.lastRevisionSeen = self.store.menuBarRevision
            self.store.scanMenuBarIfStale(2)
        }
    }

    private func stopMenuBarRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: - 面板位置记忆

    private var rememberedFrame: NSRect? {
        get {
            guard store.rememberPanelFrame,
                  let d = UserDefaults.standard.dictionary(forKey: "panelFrame") else { return nil }
            guard let x = d["x"] as? CGFloat, let y = d["y"] as? CGFloat,
                  let w = d["w"] as? CGFloat, let h = d["h"] as? CGFloat else { return nil }
            return NSRect(x: x, y: y, width: w, height: h)
        }
        set {
            guard store.rememberPanelFrame, let r = newValue else { return }
            UserDefaults.standard.set(
                ["x": r.origin.x, "y": r.origin.y, "w": r.width, "h": r.height],
                forKey: "panelFrame"
            )
        }
    }

    private func screenContaining(_ rect: NSRect?) -> NSScreen {
        guard let rect else { return NSScreen.main ?? NSScreen.screens[0] }
        for screen in NSScreen.screens where screen.frame.intersects(rect) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens[0]
    }

    /// 判断记忆框落在哪块可见屏幕上：中心点在该屏可见区内才算有效
    /// （外接屏拔出、分辨率变化后旧坐标落空，应丢弃回默认定位）
    private func validScreen(for frame: NSRect) -> (NSScreen, NSRect)? {
        for screen in NSScreen.screens {
            let visible = screen.visibleFrame
            if visible.contains(NSPoint(x: frame.midX, y: frame.midY)) {
                return (screen, visible)
            }
        }
        return nil
    }

    /// 把面板框夹进可见区域，四边留 8pt 边距；尺寸超出屏幕则先收窄
    private func clamped(_ frame: NSRect, to visible: NSRect) -> NSRect {
        var f = frame
        f.size.width = min(f.width, visible.width - 16)
        f.size.height = min(f.height, visible.height - 16)
        let minX = visible.minX + 8
        let maxX = max(minX, visible.maxX - f.width - 8)
        let minY = visible.minY + 8
        let maxY = max(minY, visible.maxY - f.height - 8)
        f.origin.x = min(max(f.origin.x, minX), maxX)
        f.origin.y = min(max(f.origin.y, minY), maxY)
        return f
    }

    /// 屏幕布局变化（拔外接屏 / 改分辨率）后，把掉出可见区的面板拉回主屏
    private func validateFrameOnScreen() {
        guard let panel, panel.isVisible, validScreen(for: panel.frame) == nil else { return }
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        var frame = panel.frame
        frame.origin.x = visible.midX - frame.width / 2
        frame.origin.y = visible.maxY - frame.height - 8
        panel.setFrame(clamped(frame, to: visible), display: true)
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        guard !sticky, store.closeOnResign else { return }
        hide()
    }
}

func closePanel() {
    NotificationCenter.default.post(name: .barToolsRequestClose, object: nil)
}

/// 在毛玻璃之上铺一层半透明底色，保证文字在花哨壁纸/内容上依然可读
final class TintView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.55).setFill()
        dirtyRect.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
