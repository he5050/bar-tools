import AppKit
import Combine

/// 菜单栏分区板：一个页面上下两段——上面是「已收进面板」，下面是「还在菜单栏」。
/// 点一下图标就在两段之间搬一次，按住拖动到另一段也一样。
final class MenuBarBoard: NSView {
    struct Item: Identifiable {
        let id: String          // "app:<bundleID>" / "sys:<index>"
        let name: String
        let icon: NSImage
        let hidden: Bool
        let searchKey: String
        /// 菜单栏项标题里的未读数（"13" / "99+"），画在图标右上角，与 App 图标上的角标一致
        var badge: String?
        /// 已收进面板但应用当前没运行：图标置灰，点按的作用是"从隐藏名单移除"而不是打开
        var inactive: Bool = false

        init(id: String, name: String, icon: NSImage, hidden: Bool, searchKey: String,
             badge: String? = nil, inactive: Bool = false) {
            self.id = id
            self.name = name
            self.icon = icon
            self.hidden = hidden
            self.searchKey = searchKey
            self.badge = badge
            self.inactive = inactive
        }
    }

    /// 从条目 id 解析 bundle id；系统项（sys:）返回 nil
    static func bundleID(of id: String) -> String? {
        guard id.hasPrefix("app:") else { return nil }
        return String(id.dropFirst(4)).split(separator: "@").first.map(String.init)
    }

    private let store: Store
    private let scroll = NSScrollView()
    private let canvas = BoardCanvas()
    /// 顶部固定分段栏：唯一的状态/数量/批量动作出口
    private let sectionBar = BoardSectionBar()

    /// 分区板过滤词：非空时上下两区按名称 / 拼音首字母筛选
    /// 过滤词一变就要重算两段内容：只在 reload 里把 filterQuery 传给 canvas 的话，
    /// 「刚创建完再赋过滤词」这条路径不会刷新，输入关键词后画面不动
    var filterQuery: String = "" {
        didSet {
            guard filterQuery != oldValue else { return }
            setNeedsReload()
        }
    }

    /// 可接收键盘方向键的格子视图，供面板串接 Tab 焦点环
    var keyboardView: NSView { canvas }

    /// 方向键/回车：面板的搜索框默认拿焦点，键盘事件由 PanelController 转发到这里
    func handleNavigationKey(_ event: NSEvent) -> Bool {
        canvas.handleNavigationKey(event)
    }

    /// 条目增减导致所需高度变化时回传给面板，让窗口跟着长/缩
    var onContentHeightChange: ((CGFloat) -> Void)?
    /// 收起 / 展开面板：由分段栏右端的 chevron 触发
    var onToggleCollapsed: (() -> Void)?
    /// 收起态只露一行图标：画布高度裁到一行，滚动整体交给展开态
    private(set) var collapsed = false

    /// 新手引导条在场时不给收起入口（收起会把引导挤爆）
    var showsCollapseToggle = true {
        didSet { sectionBar.setToggleHidden(!showsCollapseToggle) }
    }

    func setCollapsed(_ value: Bool) {
        guard collapsed != value else { return }
        collapsed = value
        sectionBar.setCollapsed(value)
        scroll.hasVerticalScroller = !value
        scroll.verticalScrollElasticity = value ? .none : .automatic
        layoutCanvas()
        onContentHeightChange?(requiredHeight)
    }

    private var bag = Set<AnyCancellable>()

    init(store: Store) {
        self.store = store
        super.init(frame: .zero)
        build()
        reload()

        // 菜单栏扫描是异步的，扫到新图标后自动重画
        store.$menuBarItems.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.setNeedsReload() }
            .store(in: &bag)
        // AX 无法枚举的状态项通过偏好兜底发现；候选集合变化也必须触发面板重绘。
        store.$noAXMenuBarApps.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.setNeedsReload() }
            .store(in: &bag)
        store.$hiddenApps.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.setNeedsReload() }
            .store(in: &bag)
        store.$hiddenSystemItems.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.setNeedsReload() }
            .store(in: &bag)
        // App 退出时 hiddenApps 不会变，但上段的格子必须跟着收起来
        store.$runningAppRevision.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.setNeedsReload() }
            .store(in: &bag)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    // MARK: - 组装

    private func build() {
        sectionBar.translatesAutoresizingMaskIntoConstraints = false
        sectionBar.onCollapseAll = { [weak self] in
            self?.store.collapseAllApps()
            self?.reload()
        }
        sectionBar.onToggleCollapsed = { [weak self] in self?.onToggleCollapsed?() }
        sectionBar.onExpandAll = { [weak self] in
            self?.store.expandAllApps()
            self?.reload()
        }
        addSubview(sectionBar)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = canvas
        addSubview(scroll)

        // 滚到下半段时让分段栏切换高亮，充当「我现在在哪一区」的位置指示
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollBoundsChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView
        )

        canvas.onToggle = { [weak self] item in self?.toggle(item) }
        canvas.onReorder = { [weak self] hidden, visible in
            guard let self else { return }
            // 过滤态只显示子集：直接把当前两段落盘会把没显示出来的项从顺序里抹掉（23 条变 2 条）。
            // 用完整列表做底，只把子集占用的位置按新相对顺序重排。
            let allHidden = self.sorted(self.hiddenItems(applyFilter: false)).map(\.id)
            let allVisible = self.sorted(self.visibleItems(applyFilter: false)).map(\.id)
            self.store.saveBoardOrder(
                BoardOrderMerge.merging(allHidden, reordered: hidden.map(\.id))
                + BoardOrderMerge.merging(allVisible, reordered: visible.map(\.id))
            )
        }
        canvas.onIgnore = { [weak self] item in
            guard let bid = MenuBarBoard.bundleID(of: item.id) else { return }
            self?.store.ignoreApp(bid)
            self?.reload()
        }
        canvas.onReveal = { [weak self] item in
            guard let bid = MenuBarBoard.bundleID(of: item.id),
                  let path = self?.store.appPath(for: bid) else { return }
            NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
        }
        canvas.onActivate = { [weak self] item in
            guard let self else { return }
            if item.id.hasPrefix("sys:") {
                // 系统图标没有可打开的应用，只用一句提示，不擅自拉起系统设置
                self.store.showToast("系统图标没有可打开的应用，拖动可移入面板")
                return
            }
            guard let bundleID = Self.bundleID(of: item.id) else { return }
            if item.hidden && item.inactive {
                // 未运行的隐藏项：打开它只会再被藏起来，这里按"恢复"处理
                self.store.setAppHidden(bundleID, hidden: false)
                self.store.showToast("\(item.name) 未运行，已从隐藏名单移除")
                self.reload()
                return
            }
            btlog("activate \(bundleID)")
            self.store.activateApp(bundleID)
            closePanel()
        }
        canvas.onCopyID = { [weak self] item in
            guard let bid = MenuBarBoard.bundleID(of: item.id) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(bid, forType: .string)
            self?.store.showToast("已复制标识")
        }

        NSLayoutConstraint.activate([
            sectionBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            sectionBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            sectionBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            sectionBar.heightAnchor.constraint(equalToConstant: 26),

            scroll.topAnchor.constraint(equalTo: sectionBar.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    // MARK: - 数据

    /// 上一轮条目签名：内容集合 / 顺序未变时跳过重绘，避免扫描波动触发整板闪烁
    private var lastContentSignature = ""

    /// 刚放回菜单栏、AX 扫描尚未确认的 App：先占位，避免图标「点一下就消失」再蹦出来
    private var pendingVisibleApps: Set<String> = []

    /// 同一轮里多个 publisher 会同时变化（例如隐藏名单 + 系统项一起改），
    /// 直接连调 reload 会把 items 列表、SF Symbol、两遍高度计算白跑一次
    private var reloadScheduled = false

    func setNeedsReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            self.reload()
        }
    }

    func reload() {
        // 注意：这里绝对不能主动 scanMenuBar()——扫描完成会更新 menuBarItems，
        // 再触发一次 reload，形成死循环（实测把 CPU 打到 90%、整机卡顿）
        store.scanMenuBarIfStale(15)
        let hidden = sorted(hiddenItems())
        let visible = sorted(visibleItems())
        // 签名要带上「在哪一段」「段内顺序」，以及会直接画在格子上的状态：
        // 只认 id 的话，App 启动/退出（inactive 翻转）、未读数变化、名称变化都不会重绘，
        // 格子会一直停在旧状态——点一下还会按旧状态执行（例如把已运行的 App 当"未运行"从名单移除）
        func signaturePart(_ items: [Item]) -> String {
            let parts: [String] = items.map { item in
                let section: String = item.hidden ? "h" : "v"
                let state: String = item.inactive ? "i" : "a"
                let badge: String = item.badge ?? ""
                return item.id + "/" + section + "/" + state + "/" + badge + "/" + item.name
            }
            return parts.joined(separator: "§")
        }
        let signature = "H:" + signaturePart(hidden) + "|V:" + signaturePart(visible)
        canvas.filterQuery = filterQuery
        if signature != lastContentSignature {
            btlog("board changed hidden=\(hidden.count) visible=\(visible.count) V=[\(visible.map(\.id).joined(separator: "|"))]")
            lastContentSignature = signature
            canvas.setSections(hidden: hidden, visible: visible)
        }
        layoutCanvas()
        let filtering = !filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let totalHidden = filtering ? hiddenItems(applyFilter: false).count : hidden.count
        let totalVisible = filtering ? visibleItems(applyFilter: false).count : visible.count
        sectionBar.update(hiddenCount: hidden.count, visibleCount: visible.count,
                          totalHidden: totalHidden, totalVisible: totalVisible,
                          filtering: filtering)
        updateSectionBarActive()
        onContentHeightChange?(requiredHeight)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - 分段栏 / 滚动

    @objc private func scrollBoundsChanged() {
        updateSectionBarActive()
        // 滚动只改 clipView 的 bounds，不会触发画布 layout：无障碍元素的屏幕矩形要手动跟
        canvas.refreshAccessibilityFrames()
    }

    /// 面板移动/缩放后同步 VoiceOver 的命中矩形
    func refreshAccessibilityFrames() {
        canvas.refreshAccessibilityFrames()
    }

    /// 视口中线落在哪一区，分段栏就高亮哪一区；内容一屏放得下时两区同色，不虚构「当前区」
    private func updateSectionBarActive() {
        let viewport = scroll.contentSize.height
        guard canvas.frame.height > viewport + 1 else {
            sectionBar.setNeutral()
            return
        }
        let center = scroll.contentView.bounds.origin.y + viewport / 2
        sectionBar.setActive(hidden: center < canvas.sectionBoundary(forWidth: scroll.contentSize.width))
    }

    /// 内容能全部放下就长到内容高度，放不下封顶后滚动
    var requiredHeight: CGFloat {
        if collapsed { return Theme.collapsedRowHeight + 36 }
        let content = canvas.contentHeight(forWidth: Theme.width)
        return min(440, max(180, content + 36))
    }

    override func layout() {
        super.layout()
        layoutCanvas()
    }

    private func layoutCanvas() {
        let width = scroll.contentSize.width
        guard width > 10 else { return }
        let height = collapsed ? Theme.collapsedRowHeight : canvas.contentHeight(forWidth: width)
        canvas.setFrameSize(NSSize(width: width, height: height))
        updateSectionBarActive()
    }

    /// 系统图标按真实菜单栏的形态渲染（等比、电池带电量与充电闪电、时间是文字）
    private func systemIcon(_ entry: SystemMenuBarCatalog.Item) -> NSImage {
        SystemGlyph.image(for: entry, box: 32)
    }

    /// 按用户拖动过的顺序排，没排过的接在原顺序后面
    private func sorted(_ items: [Item]) -> [Item] {
        guard !store.boardOrder.isEmpty else { return items }
        // 必须容忍重复 id：导入备份/历史数据里出现两条同 id 时，
        // Dictionary(uniqueKeysWithValues:) 会直接 fatal error 把常驻进程干掉
        let ranks = Dictionary(
            store.boardOrder.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return items.enumerated().sorted { a, b in
            let ra = ranks[a.element.id] ?? Int.max
            let rb = ranks[b.element.id] ?? Int.max
            return ra == rb ? a.offset < b.offset : ra < rb
        }.map(\.element)
    }

    private func hiddenItems(applyFilter: Bool = true) -> [Item] {
        var result: [Item] = []
        let own = Bundle.main.bundleIdentifier

        for bundleID in store.hiddenApps.sorted() where bundleID != own {
            guard !store.isIgnored(bundleID) else { continue }
            // 隐藏名单里可能留着已经退出的 App：它现在没有菜单栏图标，但名单还在。
            // 以前这种条目直接不出格，用户既看不到"我还藏着它"，也没法在它没运行时恢复。
            // 现在给一格置灰的：点按 = 从隐藏名单移除；App 卸干净了（找不到安装路径）才不出格。
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
            let path = store.appPath(for: bundleID)
            guard running != nil || path != nil else { continue }
            let bundle = path.flatMap { Bundle(path: $0) }
            let name = running?.localizedName
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? bundleID
            let icon = running.map { IconCache.shared.icon(pid: $0.processIdentifier) }
                ?? path.map { IconCache.shared.icon(path: $0) }
                ?? NSImage()
            result.append(Item(id: "app:\(bundleID)", name: name, icon: icon, hidden: true,
                               searchKey: AppCatalog.searchKey(for: name), inactive: running == nil))
        }

        for entry in SystemMenuBarCatalog.allItems where store.isSystemItemHidden(entry.index) {
            let icon = systemIcon(entry)
            result.append(Item(id: "sys:\(entry.index)", name: entry.name, icon: icon, hidden: true,
                               searchKey: AppCatalog.searchKey(for: entry.name)))
        }
        return applyFilter ? result.filter(matchesQuery) : result
    }

    /// 关键词匹配：名称包含，或拼音首字母 / 全拼包含
    private func matchesQuery(_ item: Item) -> Bool {
        let q = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        return item.name.lowercased().contains(q) || item.searchKey.contains(q)
    }

    private func visibleItems(applyFilter: Bool = true) -> [Item] {
        var result: [Item] = []
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()

        // 1. 菜单栏上真实存在的第三方图标（按菜单栏从左到右的顺序）
        for item in store.menuBarItems {
            let app = NSRunningApplication(processIdentifier: item.pid)
            guard let bundleID = app?.bundleIdentifier,
                  bundleID != own, !store.isAppHidden(bundleID),
                  !MenuBarHider.shared.nativeHiddenBundleIDs.contains(bundleID),
                  !store.isIgnored(bundleID) else { continue }
            let icon = IconCache.shared.icon(pid: item.pid)
            // 同一个 App 在菜单栏上可能有多枚图标，按扫描 id 区分；名字用 AX 标题区分
            let base = app?.localizedName ?? item.appName
            let extra = item.title
            // 未读数单独抽出来画角标：名字只留 App 名，与菜单栏 / Dock 上「图标 + 右上角红点」一致
            let badge = Self.badge(from: extra)
            let label = badge != nil
                ? base
                : ((extra.isEmpty || extra == base || extra == "未知图标") ? base : "\(base)·\(extra)")
            let key = seen.insert(bundleID).inserted ? "app:\(bundleID)" : "app:\(bundleID)@\(item.id)"
            result.append(Item(id: key, name: label, icon: icon, hidden: false,
                               searchKey: AppCatalog.searchKey(for: label), badge: badge))
        }

        // 1.5 刚放回菜单栏、扫描还没跟上的 App：先占位，等扫描确认后再交回正常流程
        pendingVisibleApps.subtract(seen)
        for bundleID in pendingVisibleApps.sorted() where !seen.contains(bundleID) {
            guard !store.isAppHidden(bundleID),
                  !MenuBarHider.shared.nativeHiddenBundleIDs.contains(bundleID), !store.isIgnored(bundleID),
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { continue }
            seen.insert(bundleID)
            let name = app.localizedName ?? bundleID
            result.append(Item(id: "app:\(bundleID)", name: name,
                               icon: IconCache.shared.icon(pid: app.processIdentifier),
                               hidden: false,
                               searchKey: AppCatalog.searchKey(for: name)))
        }

        // 2. 少数 App 的菜单栏图标不走辅助功能（NSStatusItem 没暴露 AX），扫不到但白名单照样能隐藏。
        //    候选 = 已知个案 + 偏好域探测到的（StatusItemProbe），不广撒网
        let extraBundleIDs = Array(store.noAXMenuBarApps).sorted()
        for bundleID in extraBundleIDs {
            guard !seen.contains(bundleID), !store.isAppHidden(bundleID),
                  !MenuBarHider.shared.nativeHiddenBundleIDs.contains(bundleID), !store.isIgnored(bundleID),
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { continue }
            seen.insert(bundleID)
            let icon = IconCache.shared.icon(pid: app.processIdentifier)
            let name = app.localizedName ?? bundleID
            result.append(Item(id: "app:\(bundleID)",
                               name: name,
                               icon: icon, hidden: false,
                               searchKey: AppCatalog.searchKey(for: name)))
        }

        // 3. 还在菜单栏的系统图标
        for entry in SystemMenuBarCatalog.allItems where !store.isSystemItemHidden(entry.index) {
            let icon = systemIcon(entry)
            result.append(Item(id: "sys:\(entry.index)", name: entry.name, icon: icon, hidden: false,
                               searchKey: AppCatalog.searchKey(for: entry.name)))
        }
        return applyFilter ? result.filter(matchesQuery) : result
    }

    /// 菜单栏项标题是「纯未读数」（13 / 99+ / 13条）时当作角标；带任何 App 名或状态词就仍按名称后缀处理，
    /// 免得把 "Clash Verge" / "Docker Desktop 运行中" 这类标题误判成数字
    static func badge(from title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 8 else { return nil }
        // 允许数字旁的标点与「条 / 未读 / 新消息」这类量词，但标题里一旦出现 App 名或状态词就交回名称后缀
        let allowed = Set("+,，、· 　条未读消息新")
        guard trimmed.allSatisfy({ $0.isNumber || allowed.contains($0) }) else { return nil }
        let digits = trimmed.filter { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return trimmed.contains("+") ? digits + "+" : digits
    }

    private func toggle(_ item: Item) {
        let idParts = item.id.split(separator: ":", maxSplits: 1).map(String.init)
        guard idParts.count == 2 else { return }
        if idParts[0] == "app" {
            // 同一 App 的第二枚图标 id 形如 app:bundle@pid-index-x，隐藏粒度仍是整个 App
            let bundleID = idParts[1].split(separator: "@").first.map(String.init) ?? idParts[1]
            // 置灰的隐藏项（应用没在运行）没有状态项可搬，点按/拖动只做一件事：从隐藏名单恢复
            if item.hidden && item.inactive {
                store.setAppHidden(bundleID, hidden: false)
                store.showToast("已从隐藏名单移除 · \(item.name)")
                reload()
                return
            }
            let willHide = !item.hidden
            if willHide {
                pendingVisibleApps.remove(bundleID)
            } else {
                pendingVisibleApps.insert(bundleID)
                // 图标重新画出来需要一帧，稍后再扫一次让 AX 结果回到一致状态
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.store.scanMenuBarIfStale(0)
                }
            }
            btlog("toggle \(bundleID) -> hidden=\(willHide) hiddenNow=\(store.hiddenApps.count) pending=\(pendingVisibleApps.count)")
            store.setAppHidden(bundleID, hidden: willHide)
        } else if let index = Int(idParts[1]) {
            store.setSystemItemHidden(index, hidden: !item.hidden)
        }
        reload()
    }
}
