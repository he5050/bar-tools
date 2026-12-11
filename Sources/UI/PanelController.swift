import AppKit

extension Notification.Name {
    static let barToolsPanelWillShow = Notification.Name("BarToolsPanelWillShow")
    static let barToolsRequestClose = Notification.Name("BarToolsRequestClose")
    static let barToolsOpenSettings = Notification.Name("BarToolsOpenSettings")
    /// 面板里的右键菜单关闭了：菜单期间面板会失去 key，关闭后要判断是否把焦点还回来
    static let barToolsMenuDidClose = Notification.Name("BarToolsMenuDidClose")
}

/// 右键菜单弹出期间面板一定会 resign key，但这不是"用户点了别处"。
/// 用一个进程内的计数把这一段隔开，菜单结束后再决定面板是留还是关。
enum PanelInteraction {
    private static var menuDepth = 0
    static var isMenuOpen: Bool { menuDepth > 0 }

    static func beginMenu() { menuDepth += 1 }

    static func endMenu() {
        menuDepth = max(0, menuDepth - 1)
        if menuDepth == 0 {
            NotificationCenter.default.post(name: .barToolsMenuDidClose, object: nil)
        }
    }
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
                // 中文输入法正在组字时，Esc 是"取消候选"，不能把面板一起关掉
                if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() {
                    return event
                }
                // 有搜索词时先清空，符合 macOS 搜索框习惯；再按一次才关面板
                if self.panelView?.clearSearchIfNeeded() == true { return nil }
                self.hide(reason: "esc")
                return nil
            }
            // 搜索框默认吃键盘，但方向键/回车想要的是"在格子里走"，这里转给分区板
            if self.panelView?.handleBoardNavigation(event) == true { return nil }
            return event
        }

        NotificationCenter.default.addObserver(
            forName: .barToolsRequestClose,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hide(reason: "requestClose")
        }

        // 右键菜单关掉后：面板还开着就把 key 要回来（否则方向键、Esc 全失效），
        // 应用已经切走了（比如点了"打开应用"）就跟随原来的失焦逻辑收起
        NotificationCenter.default.addObserver(
            forName: .barToolsMenuDidClose,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if NSApp.isActive {
                panel.makeKey()
            } else if !self.sticky, self.store.closeOnResign {
                self.hide(reason: "menuClose")
            }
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
        // 图标画布有自己的拖拽手势；禁用整窗背景拖动，避免两个拖动同时生效。
        // 空白画布与页脚抓手通过 performDrag 显式移动面板。
        panel.isMovableByWindowBackground = false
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
    /// 供 AppDelegate 判断"面板自己是不是已经开着"，避免把自己的窗口当成别人挡路
    var window: NSWindow? { panel }

    // MARK: - Show / hide

    func toggle(anchor: NSRect?) {
        let panel = ensurePanel()
        if panel.isVisible {
            // 这次收起是用户主动点的图标：紧接着 App 会被激活，不能让 becomeActive 又把它拉回来
            hide(userInitiated: true, reason: "toggle")
        } else {
            show(anchor: anchor)
        }
    }

    /// 刚刚被用户主动收起：`applicationDidBecomeActive` 触发的 reveal 要在这段时间窗口内让路
    private var suppressRevealUntil = Date.distantPast
    var isRevealSuppressed: Bool { Date() < suppressRevealUntil }
    /// 本次显示的时刻：用来识别"刚拉起来就被系统收回 key"的误判
    private var shownAt = Date.distantPast
    /// 这次是悬停打开的：鼠标离开面板就自动收起（只对悬停路径生效，点开的不跟鼠标）
    private var hoverOpened = false
    private var hoverWatch: Timer?
    /// 本次打开时状态项在屏幕上的矩形：点/悬停只豁免这一块，不再豁免整条菜单栏
    private var menuBarAnchor: NSRect?

    /// activateApp=false 给悬停展开用：不抢前台 App 的焦点，只把面板浮上来
    func show(anchor rawAnchor: NSRect?, activateApp: Bool = true) {
        let panel = ensurePanel()
        let anchor = validAnchor(rawAnchor)
        menuBarAnchor = anchor
        // 已在显示：只前置，不重算位置，避免重复打开时面板跳位
        if panel.isVisible {
            panel.orderFrontRegardless()
            return
        }

        let size = NSSize(width: Theme.width, height: panelView?.desiredHeight ?? Theme.height)
        // 只有用户真的拖动过面板（panelFramePinned）才按记忆位置打开；
        // 旧的 panelFrame 是每次 show 顺手写的，不代表用户摆过位置
        let pinned = UserDefaults.standard.bool(forKey: "panelFramePinned")
        let frame: NSRect
        if activateApp, pinned, let remembered = rememberedFrame, let (_, visible) = validScreen(for: remembered) {
            var r = remembered
            r.size = size
            frame = clamped(r, to: visible)
        } else if let anchor {
            // 贴在状态栏按钮下方：水平对齐按钮中心，顶部压到菜单栏下沿
            let visible = screenContaining(anchor).visibleFrame
            var x = anchor.midX - size.width / 2
            x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
            let y = visible.maxY - size.height - 8
            frame = clamped(NSRect(x: x, y: y, width: size.width, height: size.height), to: visible)
        } else {
            // 没有可信锚点时贴右上角：菜单栏工具的默认落点不该飘到屏幕中间或左上角
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let x = visible.maxX - size.width - 8
            let y = visible.maxY - size.height - 8
            frame = clamped(NSRect(x: x, y: y, width: size.width, height: size.height), to: visible)
        }

        programmaticFrameChange = true
        panel.setFrame(frame, display: true)
        programmaticFrameChange = false
        if activateApp {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            // 后台常驻的 App 抢不到激活时，至少保证面板浮在最前面
            if !NSApp.isActive { panel.orderFrontRegardless() }
        } else {
            // 悬停打开只显示、不激活：非激活面板去 makeKey 会被系统立刻收回，
            // resignKey 又把面板关掉（表现为"悬停展开 1 秒后自己消失"），
            // 而且会把你正在别的 App 里打的字抢走
            panel.orderFrontRegardless()
        }
        shownAt = Date()
        hoverOpened = !activateApp
        if hoverOpened { startHoverWatch() }
        btlog("panel.show frame=\(panel.frame) anchor=\(anchor.map { "\($0)" } ?? "nil") visible=\(panel.isVisible) active=\(NSApp.isActive) hover=\(!activateApp)")

        panelView?.showTidy()   // 单页面板：打开即是分区板
        // 只有"用户主动打开"才把焦点放进搜索框；悬停打开不抢键盘
        if activateApp { panelView?.focusSearchOnOpen() }
        store.scanMenuBarIfStale(1)  // 打开面板就要看到「此刻真实的菜单栏」，闸门压到 1s
        startMenuBarRefresh()
        startOutsideClickWatch()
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
        programmaticFrameChange = true
        panel.setFrame(frame, display: true, animate: panel.isVisible)
        programmaticFrameChange = false
        panelView?.refreshAccessibilityFrames()
    }

    func showTidy() {
        panelView?.showTidy()
    }

    func hide(userInitiated: Bool = false, reason: String = "manual") {
        // 已经收起就别重复 orderOut：收起链条上常有 esc/resignKey 接连到达
        guard panel?.isVisible == true else { return }
        if userInitiated { suppressRevealUntil = Date().addingTimeInterval(0.6) }
        btlog("panel.hide\(userInitiated ? " user=true" : "") reason=\(reason)")
        stopMenuBarRefresh()
        stopOutsideClickWatch()
        stopHoverWatch()
        hoverOpened = false
        panel?.orderOut(nil)
    }

    // MARK: - 点击面板外收起

    /// 非激活面板拿不到稳定的 key 状态，靠 resignKey 判断"点了别处"会把面板误关；
    /// 改成直接监听全局鼠标按下，落点不在面板里就收起
    private var outsideClickMonitor: Any?

    private func startOutsideClickWatch() {
        stopOutsideClickWatch()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible,
                  !self.sticky, self.store.closeOnResign else { return }
            let point = NSEvent.mouseLocation
            guard !panel.frame.contains(point) else { return }
            if PanelInteraction.isMenuOpen { return }
            // 只豁免自己的状态项：那是「再点一下收起」的入口，先 hide 会让按钮动作又 show 回来。
            // 整条菜单栏都豁免的话，点 Apple 菜单 / 别的图标时面板不会收（实测）
            if let anchor = self.menuBarAnchor, anchor.insetBy(dx: -4, dy: -6).contains(point) {
                return
            }
            self.hide(reason: "outsideClick")
        }
    }

    /// 悬停打开的面板：指针离开面板（且不在菜单栏条带里）就收起。
    /// 以前靠 resignKey 误打误撞来实现，面板一稳定反而"划开也不收"，这里补上显式路径
    private func startHoverWatch() {
        stopHoverWatch()
        // 用定时器直接读全局鼠标位置，不依赖 mouseMoved 事件：面板是非激活窗口，
        // 合成/跨 App 的移动事件不保证送到，读坐标最稳
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible, self.hoverOpened else { return }
            let point = NSEvent.mouseLocation
            if panel.frame.contains(point) { return }
            // 回到自己的状态项不算离开：那里由悬停/点击自己处理，先收会闪。
            // 移到别的菜单栏项/Apple 菜单则应该收起
            if let anchor = self.menuBarAnchor, anchor.insetBy(dx: -4, dy: -6).contains(point) {
                return
            }
            self.hide(reason: "hoverOut")
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverWatch = timer
    }

    private func stopHoverWatch() {
        hoverWatch?.invalidate()
        hoverWatch = nil
    }

    private func stopOutsideClickWatch() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    // MARK: - 面板可见期间的增量刷新

    private var refreshTimer: Timer?

    /// 面板开着的时候每 5s 增量扫一次：在别的 App 设置里刚开启的菜单栏图标，
    /// 不用关掉面板重开就能进来（扫描内部有防重入与时间闸）
    private func startMenuBarRefresh() {
        guard refreshTimer == nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self, self.isVisible else { return }
            // 一次全量 AX 扫描实测 300ms；App 启停已有 2s 轮询和启动补扫，
            // 面板保底从 2.5s 降到 5s，避免面板打开期间持续占用 10%+ 的扫描时间。
            self.store.scanMenuBarIfStale(4)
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
        programmaticFrameChange = true
        panel.setFrame(clamped(frame, to: visible), display: true)
        programmaticFrameChange = false
        panelView?.refreshAccessibilityFrames()
    }

    // MARK: - NSWindowDelegate

    /// show / resize 里自己改 frame 不该被当成"用户摆了位置"
    private var programmaticFrameChange = false
    private var pendingFrameSave: DispatchWorkItem?

    func windowDidMove(_ notification: Notification) {
        panelView?.refreshAccessibilityFrames()
        guard let panel, panel.isVisible, !programmaticFrameChange else { return }
        // 高度变化/显示时的动画也会触发 didMove；只有鼠标按着拖才算用户摆了位置
        guard NSEvent.pressedMouseButtons & 0x1 != 0 else { return }
        guard store.rememberPanelFrame else { return }
        // 拖动时 windowDidMove 每个事件都来；落盘和日志去抖到 0.35s，
        // 避免一次拖动写几十次 UserDefaults、刷几十行日志
        UserDefaults.standard.set(true, forKey: "panelFramePinned")
        pendingFrameSave?.cancel()
        let frame = panel.frame
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.rememberedFrame = frame
            btlog("panel moved frame=\(frame)")
        }
        pendingFrameSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func windowDidResignKey(_ notification: Notification) {
        // 右键菜单自己也是窗口，弹出时面板必然失 key——那不是"点了别处"
        guard !PanelInteraction.isMenuOpen else { return }
        // 只处理"应用还在前台、焦点被自己的别的窗口拿走"这一种。
        // 应用整个被切到后台时（LSUIElement + 非激活面板很常见）不该跟着藏面板：
        // 系统经常在面板刚显示后把激活还给上一个 App，那样面板会显示不到一秒就自己消失。
        // 后台时的"点别处关闭"交给 show() 里装的全局点击监听。
        guard NSApp.isActive else { return }
        guard !sticky, store.closeOnResign else { return }
        // 面板刚被拉起来这一秒里，系统正在把激活/key 还给上一个 App：这时 resignKey
        // 不代表"用户点了别处"，跟着收起就是"悬停打开后 1 秒自己消失"
        guard Date().timeIntervalSince(shownAt) > 1.2 else {
            btlog("panel resign key ignored grace")
            return
        }
        hide(reason: "resignKey")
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
