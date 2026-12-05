import AppKit
import QuartzCore

/// 分区板画布：自绘图标格、拖动换位、让位/入场/退场动效。
final class BoardCanvas: NSView {
    private var lastTipSignature = ""
    private var hiddenItems: [MenuBarBoard.Item] = []
    private var visibleItems: [MenuBarBoard.Item] = []
    var onToggle: ((MenuBarBoard.Item) -> Void)?
    /// 单击格子 = 打开应用；搬移分组只走拖动
    var onActivate: ((MenuBarBoard.Item) -> Void)?
    var onReorder: (([MenuBarBoard.Item], [MenuBarBoard.Item]) -> Void)?
    var onIgnore: ((MenuBarBoard.Item) -> Void)?
    var onReveal: ((MenuBarBoard.Item) -> Void)?
    var onCopyID: ((MenuBarBoard.Item) -> Void)?

    private var contextItem: MenuBarBoard.Item?

    /// 当前过滤词（来自分区板搜索框），用于空态文案
    var filterQuery: String = ""

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // layer 缓存：拖动高频重绘时避免透明背景反复擦除造成闪烁
        wantsLayer = true
        layer?.backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    private var cellW: CGFloat = 60
    private let cellH: CGFloat = 56
    private let minCellW: CGFloat = 56
    private let gap: CGFloat = 12
    private let inset: CGFloat = 16
    private let sectionGap: CGFloat = 20
    private let iconSize: CGFloat = 32
    /// 栅格左边距，与分段栏、搜索框对齐
    private var gridInsetX: CGFloat = 16

    private struct Slot {
        let rect: NSRect
        let item: MenuBarBoard.Item
        let inHiddenSection: Bool
    }
    private var slots: [Slot] = []
    private var hiddenSectionEnd: CGFloat = 0
    private var hiddenTop: CGFloat = 0
    private var visibleTop: CGFloat = 0

    private var hoveredID: String?
    /// 键盘选中的条目 id（不是下标：拖动换位会让下标指向别人，选中环就跑到隔壁格子上）
    private var selectedID: String?

    private var dragItem: MenuBarBoard.Item?
    private var dragPoint: NSPoint?
    private var dragFromHidden = false
    private var dragging = false
    private var downPoint: NSPoint = .zero
    private var pressed: Slot?

    /// VoiceOver 可读的条目元素（与 slots 一一对应）
    private var axElements: [SlotAXElement] = []

    /// 条目几何补间动画器：让位滑动 / 入场缩放淡入 / 退场淡出
    private let animator = SlotAnimator()
    /// 上一轮条目快照，供退场动画绘制图标与名称
    private var itemSnapshot: [String: MenuBarBoard.Item] = [:]
    private var lastSignature = ""

    /// 上一轮每条目的位置与所属区，用于判定跨组搬移（跨区那一步交给 animator 的抛物线）
    private var prevSlotMap: [String: (rect: NSRect, inHidden: Bool)] = [:]

    func setSections(hidden: [MenuBarBoard.Item], visible: [MenuBarBoard.Item]) {
        hiddenItems = hidden
        visibleItems = visible
        selectedID = nil
        animator.host = self
        needsLayout = true
        needsDisplay = true
    }

    // MARK: 布局

    private func columns(forWidth width: CGFloat) -> Int {
        gridMetrics(forWidth: width).cols
    }

    /// 列数与格宽随可用宽度一起算：格宽吃掉余量，栅格左右对齐同一内边距
    private func gridMetrics(forWidth width: CGFloat) -> (cols: Int, cellW: CGFloat) {
        let usable = width - inset * 2 + gap
        let cols = max(1, Int(usable / (minCellW + gap)))
        let cell = floor((usable - CGFloat(cols - 1) * gap) / CGFloat(cols))
        return (cols, max(minCellW, cell))
    }

    private func rows(_ count: Int, columns cols: Int) -> Int {
        count == 0 ? 1 : Int(ceil(Double(count) / Double(cols)))
    }

    func contentHeight(forWidth width: CGFloat) -> CGFloat {
        let cols = columns(forWidth: width)
        let h1 = CGFloat(rows(hiddenItems.count, columns: cols)) * (cellH + gap)
        let h2 = CGFloat(rows(visibleItems.count, columns: cols)) * (cellH + gap)
        return inset + h1 + sectionGap + h2 - gap + inset
    }

    /// 分段栏用：两区交界与各区顶部按当前宽度直接算出，不依赖是否已经绘制过
    func sectionBoundary(forWidth width: CGFloat) -> CGFloat {
        let cols = columns(forWidth: width)
        return inset + CGFloat(rows(hiddenItems.count, columns: cols)) * (cellH + gap) + sectionGap / 2
    }

    var hiddenTopY: CGFloat { inset }

    func visibleTop(forWidth width: CGFloat) -> CGFloat {
        sectionBoundary(forWidth: width) + sectionGap / 2
    }

    /// 只算几何：格子矩形与两段边界。**不碰视图层级、不碰无障碍树、不推动画**——
    /// 这段会在 draw 里被调用（命中测试也要用它），而 AppKit 的绘制期不该改视图状态。
    private func computeGeometry(width: CGFloat) {
        slots.removeAll()
        let metrics = gridMetrics(forWidth: width)
        let cols = metrics.cols
        cellW = metrics.cellW
        gridInsetX = inset
        var y = inset

        func place(_ items: [MenuBarBoard.Item], inHidden: Bool, y top: CGFloat) -> CGFloat {
            var row = 0
            for (index, item) in items.enumerated() {
                row = index / cols
                let col = index % cols
                let rect = NSRect(x: gridInsetX + CGFloat(col) * (cellW + gap),
                                  y: top + CGFloat(row) * (cellH + gap),
                                  width: cellW, height: cellH)
                slots.append(Slot(rect: rect, item: item, inHiddenSection: inHidden))
            }
            let usedRows = items.isEmpty ? 1 : row + 1
            return top + CGFloat(usedRows) * (cellH + gap)
        }

        y = place(hiddenItems, inHidden: true, y: y)
        hiddenTop = inset
        hiddenSectionEnd = y + sectionGap / 2
        y += sectionGap
        visibleTop = y
        _ = place(visibleItems, inHidden: false, y: y)
    }

    /// 布局副作用：tooltip、无障碍元素、动画目标。只在 layout 里跑，且内容变了才重建
    private func syncDecorations(width: CGFloat) {
        // tooltip 只在"格子集合真的变了"时重建：之前每次重绘都删了再加，鼠标划过面板时开销白白翻倍
        // 角标数字要进签名：未读数变了，tooltip 与 AX 标签都得跟着更新
        // id 之外还要带上运行态 / 名称 / 角标：App 启动退出时格子位置没变，
        // 但 AX 的 value/help 与 tooltip 必须从"应用未运行"改成"已收进面板"
        // 拆成显式语句：写成一条长拼接时，旧版 Swift 编译器会报
        // "unable to type-check this expression in reasonable time"（CI macos-15 实测）
        let parts: [String] = slots.map { slot in
            let state: String = slot.item.inactive ? "i" : "a"
            let badge: String = slot.item.badge ?? ""
            return slot.item.id + "/" + state + "/" + slot.item.name + "/" + badge
        }
        let tipSignature: String = parts.joined(separator: ",") + "@" + String(Int(width))
        if tipSignature != lastTipSignature {
            lastTipSignature = tipSignature
            removeAllToolTips()
            if !slots.isEmpty {
                addToolTip(NSRect(x: 0, y: 0, width: width, height: bounds.height), owner: self, userData: nil)
            }
            rebuildAXElements()
            // 格子增减/换位后手型热区要跟着重算，否则光标会在旧位置继续显示成可点击
            window?.invalidateCursorRects(for: self)
        }

        // 动画对齐：仅在格子集合 / 顺序 / 宽度变化时触发一次补间，避免每帧重置动画
        if tipSignature != lastSignature {
            lastSignature = tipSignature
            // 容忍重复 id：一个重复就 fatalError 把常驻进程干掉，风险远大于取第一条
            let targets = Dictionary(slots.map { ($0.item.id, $0.rect) }, uniquingKeysWith: { first, _ in first })

            // 对比上一轮所属区：换了区就带一条抛物线，方向跟位移一致
            var arcs: [String: CGFloat] = [:]
            var nextMap: [String: (rect: NSRect, inHidden: Bool)] = [:]
            for slot in slots {
                nextMap[slot.item.id] = (slot.rect, slot.inHiddenSection)
                guard let old = prevSlotMap[slot.item.id], old.inHidden != slot.inHiddenSection else { continue }
                let dy = slot.rect.midY - old.rect.midY
                // 弧高按实际位移给：近距离几乎直线，跨得远才有「抛过去」的观感
                let span = max(abs(dy), abs(slot.rect.midX - old.rect.midX))
                let height = min(24, span * 0.2)
                arcs[slot.item.id] = dy > 0 ? height : -height
            }
            prevSlotMap = nextMap

            animator.sync(targets: targets, arcs: arcs, interactive: dragging)
            var snapshot = itemSnapshot
            for slot in slots { snapshot[slot.item.id] = slot.item }
            let alive = Set(targets.keys)
            snapshot = snapshot.filter { alive.contains($0.key) || animator.isLeaving($0.key) }
            itemSnapshot = snapshot
        }
    }

    /// 无障碍元素的 frame 是建时算好的屏幕矩形；滚动、移窗、改高度都不会重建元素，
    /// 这里按当前几何重算一遍，VoiceOver 的命中区才不会停在旧位置。
    func refreshAccessibilityFrames() {
        guard !axElements.isEmpty, axElements.count == slots.count else { return }
        let windowOrigin = window.map { $0.convertPoint(toScreen: .zero) }
        for (element, slot) in zip(axElements, slots) {
            if let windowOrigin {
                let inWindow = convert(slot.rect, to: nil)
                element.setAccessibilityFrame(NSRect(x: windowOrigin.x + inWindow.minX,
                                                     y: windowOrigin.y + inWindow.minY,
                                                     width: inWindow.width, height: inWindow.height))
            } else {
                element.setAccessibilityFrame(slot.rect)
            }
        }
    }

    private func rebuildAXElements() {
        axElements = slots.map { slot in
            let element = SlotAXElement()
            element.setAccessibilityFrame(self.window?.convertToScreen(self.convert(slot.rect, to: nil as NSView?)) ?? slot.rect)
            element.setAccessibilityLabel(slot.item.badge.map { "\(slot.item.name)，\($0) 条未读" } ?? slot.item.name)
            let state: String
            if slot.item.hidden && slot.item.inactive {
                state = "已收进面板，应用未运行"
            } else {
                state = slot.item.hidden ? "已收进面板" : "仍在菜单栏"
            }
            element.setAccessibilityValue(state)
            element.setAccessibilityHelp(slot.item.inactive
                ? "点按从隐藏名单移除；应用没在运行，没有可搬移的图标"
                : "点按打开应用；拖动可在已收纳与菜单栏之间搬移")
            element.onPress = { [weak self] in self?.onActivate?(slot.item) }
            element.onMove = { [weak self] in self?.onToggle?(slot.item) }
            return element
        }
        setAccessibilityRole(.group)
        setAccessibilityChildren(axElements)
    }

    // MARK: 绘制

    override func layout() {
        super.layout()
        let width = bounds.width
        guard width > 10 else { return }
        computeGeometry(width: width)
        syncDecorations(width: width)
        refreshAccessibilityFrames()
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width
        // 绘制只算几何（纯值计算），动画/tooltip/AX 统一在 layout 里做
        computeGeometry(width: width)

        let filtering = !filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let hiddenBand = NSRect(x: 0, y: inset, width: width,
                                height: max(0, hiddenSectionEnd - inset - 4))
        if hiddenItems.isEmpty {
            drawHint(filtering ? "已隐藏项中无匹配" : "还没有隐藏任何 App", in: hiddenBand)
        }

        // 分隔线
        let lineY = hiddenSectionEnd
        Theme.separator.setFill()
        NSRect(x: inset, y: lineY, width: width - inset * 2, height: 1).fill()

        let visibleTop = lineY + sectionGap / 2

        if visibleItems.isEmpty {
            let band = NSRect(x: 0, y: visibleTop, width: width,
                              height: max(0, bounds.height - inset - visibleTop))
            drawHint(filtering ? "显示项中无匹配" : "菜单栏上没有可管理的图标", in: band)
        }

        // 拖拽时高亮目标区
        if let point = dragPoint, let item = dragItem {
            let targetHidden = point.y < hiddenSectionEnd
            if targetHidden != item.hidden {
                let rect = targetHidden
                    ? NSRect(x: 0, y: 0, width: width, height: hiddenSectionEnd)
                    : NSRect(x: 0, y: hiddenSectionEnd, width: width, height: bounds.height - hiddenSectionEnd)
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: 6, dy: 4),
                                        xRadius: 10, yRadius: 10)
                Theme.stateDot.withAlphaComponent(0.08).setFill()
                path.fill()
                path.lineWidth = 1
                path.setLineDash([4, 4], count: 2, phase: 0)
                Theme.stateDot.withAlphaComponent(0.35).setStroke()
                path.stroke()
            }
        }

        for slot in slots {
            // 被拖动的条目本体不重绘，只由跟随鼠标的幽灵呈现，避免本体 + 幽灵重影闪烁
            if slot.item.id == dragItem?.id { continue }
            let rect = animator.rect(for: slot.item.id) ?? slot.rect
            // 未运行的隐藏项：压暗一档，和"点开就能用"的格子区分开
            let alpha = animator.alpha(for: slot.item.id) * (slot.item.inactive ? 0.45 : 1)
            let scale = animator.scale(for: slot.item.id)
            drawCell(slot, rect: rect, alpha: alpha, scale: scale)
        }

        // 退场快照：被搬走 / 移除的条目在旧位淡出缩小
        for leave in animator.leaving() {
            guard let item = itemSnapshot[leave.id] else { continue }
            drawLeaving(item, rect: leave.rect, alpha: leave.alpha, scale: leave.scale)
        }

        // 跟着鼠标的幽灵图标：抓起略微放大，带投影表示「离开了原位」
        if let point = dragPoint, let item = dragItem {
            let w = cellW * Motion.dragScale
            let h = cellH * Motion.dragScale
            let rect = NSRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
            let ctx = NSGraphicsContext.current?.cgContext
            ctx?.saveGState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
            shadow.shadowBlurRadius = 10
            shadow.shadowOffset = NSSize(width: 0, height: 3)
            shadow.set()
            NSColor.controlBackgroundColor.withAlphaComponent(0.95).setFill()
            NSBezierPath(roundedRect: rect, xRadius: Theme.cellRadius, yRadius: Theme.cellRadius).fill()
            ctx?.restoreGState()

            let ghostSize = iconSize * Motion.dragScale
            item.icon.draw(in: NSRect(x: rect.midX - ghostSize / 2, y: rect.midY - ghostSize / 2,
                                      width: ghostSize, height: ghostSize))
        }
    }

    /// 空态文案在该段垂直居中：原先固定贴段首，段内没内容时会贴着分隔线
    private func drawHint(_ text: String, in band: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.font(.body),
            .foregroundColor: Theme.tertiary
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let y = band.midY - size.height / 2
        let x = max(inset, band.midX - size.width / 2)
        (text as NSString).draw(at: NSPoint(x: x, y: max(band.minY, y)), withAttributes: attrs)
    }

    /// 选中环只属于键盘操作：鼠标点完、面板失去焦点时都不该留一个框。
    /// 不再要求 firstResponder 是自己：搜索框默认拿焦点，方向键由面板转发进来，
    /// 要求 isFirstResponder 会让选中环永远画不出来（方向键看起来"没反应"）
    private var showsSelectionRing: Bool {
        window?.isKeyWindow == true
    }

    private func drawCell(_ slot: Slot, rect: NSRect, alpha: CGFloat, scale: CGFloat) {
        let selected = showsSelectionRing && slot.item.id == selectedID
        let id = slot.item.id
        // hover / 按压都读自动画器的同一个时钟，切换时是淡入淡出而不是跳变
        let hover = animator.hoverAlpha(for: id)
        let press = 1 - animator.pressScale(for: id)

        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        ctx?.setAlpha(alpha)

        if selected {
            Theme.stateDot.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: rect, xRadius: Theme.cellRadius, yRadius: Theme.cellRadius).fill()
            Theme.stateDot.setStroke()
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5),
                                      xRadius: Theme.cellRadius, yRadius: Theme.cellRadius)
            border.lineWidth = 1.5
            border.stroke()
        } else {
            let amount = hover * 0.09 + press * 0.04
            if amount > 0.005 {
                NSColor.labelColor.withAlphaComponent(amount).setFill()
                let path = NSBezierPath(roundedRect: rect, xRadius: Theme.cellRadius, yRadius: Theme.cellRadius)
                path.fill()
                if hover > 0.2 {
                    Theme.hoverStroke.setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
            }
        }

        let iconScale = scale * animator.pressScale(for: id)
        let size = iconSize * iconScale
        let iconRect = NSRect(x: rect.midX - size / 2,
                              y: rect.minY + 4 - (size - iconSize) / 2,
                              width: size, height: size)
        slot.item.icon.draw(in: iconRect)
        if let badge = slot.item.badge { drawBadge(badge, iconRect: iconRect) }

        // 图标下方的名称：一眼能认出是什么 App，不用靠悬停提示
        let nameRect = NSRect(x: rect.minX - 6, y: rect.minY + 39,
                              width: rect.width + 12, height: 14)
        (slot.item.name as NSString).draw(in: nameRect, withAttributes: nameAttributes(hover: hover, selected: selected))

        ctx?.restoreGState()
    }

    /// 未读角标：图标右上角、红底白字的胶囊，和系统 Dock / 菜单栏的角标同一套语言
    private func drawBadge(_ text: String, iconRect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.font(Theme.badgeSize, .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let h: CGFloat = 11
        let w = max(h, ceil(size.width) + 8)
        // 胶囊中心对准图标右上角顶点：一半挂在外侧，只压住图标边角，不遮主体
        let rect = NSRect(x: iconRect.maxX - w / 2 + 2,
                          y: iconRect.minY - h / 2 + 1,
                          width: w, height: h)
        Theme.badge.setFill()
        NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2).fill()
        (text as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2,
                                            y: rect.midY - size.height / 2),
                                withAttributes: attrs)
    }

    /// 名称在 hover 时向主色提亮一档：可点性靠文字也读得出来，不单靠底板
    private func nameAttributes(hover: CGFloat = 0, selected: Bool = false) -> [NSAttributedString.Key: Any] {
        let base = Theme.secondary
        let color = selected ? Theme.primary
            : (base.blended(withFraction: min(1, hover) * 0.55, of: Theme.primary) ?? base)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        return [
            .font: Theme.font(Theme.gridLabelSize, .medium),
            .foregroundColor: color,
            .paragraphStyle: style
        ]
    }

    /// 退场快照：条目被搬走 / 移除时在旧位淡出缩小
    private func drawLeaving(_ item: MenuBarBoard.Item, rect: NSRect, alpha: CGFloat, scale: CGFloat) {
        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        ctx?.setAlpha(alpha)
        let size = iconSize * scale
        let iconRect = NSRect(x: rect.midX - size / 2, y: rect.midY - size / 2,
                              width: size, height: size)
        item.icon.draw(in: iconRect)
        ctx?.restoreGState()
    }

    // MARK: 交互

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        selectedID = nil
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        if !handleNavigationKey(event) { super.keyDown(with: event) }
    }

    /// 方向键 / 回车。抽成公开方法是因为面板默认把焦点放在搜索框，
    /// 键盘事件由 PanelController 转发过来，而不是走 firstResponder 链
    @discardableResult
    func handleNavigationKey(_ event: NSEvent) -> Bool {
        let cols = columns(forWidth: bounds.width)
        switch event.keyCode {
        case 123: moveSelection(colDelta: -1, rowDelta: 0, cols: cols)  // ←
        case 124: moveSelection(colDelta: 1, rowDelta: 0, cols: cols)   // →
        case 125: moveSelection(colDelta: 0, rowDelta: 1, cols: cols)   // ↓
        case 126: moveSelection(colDelta: 0, rowDelta: -1, cols: cols)  // ↑
        case 36, 49:                                                    // Enter / Space
            // 还没选中任何格子时，回车先落到第一格，避免"按了没反应"
            if selectedID == nil { moveSelection(colDelta: 0, rowDelta: 0, cols: cols) }
            activateSelected()
        default:
            return false
        }
        return true
    }

    private func moveSelection(colDelta: Int, rowDelta: Int, cols: Int) {
        guard !slots.isEmpty else { return }
        let current = selectedID.flatMap { id in slots.firstIndex { $0.item.id == id } }
        let next: Int
        if let current {
            let row = current / cols
            let col = current % cols
            let candidate = (row + rowDelta) * cols + (col + colDelta)
            next = min(max(0, candidate), slots.count - 1)
        } else {
            next = 0
        }
        selectedID = slots[next].item.id
        scrollToVisible(slots[next].rect)
        needsDisplay = true
    }

    private func activateSelected() {
        guard let id = selectedID, let idx = slots.firstIndex(where: { $0.item.id == id }) else { return }
        onActivate?(slots[idx].item)
    }

    private func hitSlot(_ point: NSPoint) -> Slot? {
        // 命中用最新几何：窗口刚 resize / 数据刚换、还没重绘时，slots 可能还是上一轮的位置
        if bounds.width > 10 { computeGeometry(width: bounds.width) }
        return slots.first { $0.rect.contains(point) }
    }

    /// 落点换算成该区里的插入下标
    private func indexFor(_ point: NSPoint, inHidden: Bool) -> Int {
        let cols = columns(forWidth: bounds.width)
        let top = inHidden ? hiddenTop : visibleTop
        let row = max(0, Int((point.y - top) / (cellH + gap)))
        let col = max(0, min(cols - 1, Int((point.x - gridInsetX + gap / 2) / (cellW + gap))))
        let count = inHidden ? hiddenItems.count : visibleItems.count
        return min(max(0, row * cols + col), max(0, count - 1))
    }

    /// 同一区内实时换位（拖动过程中就动，松手才落盘）
    private func moveItem(_ item: MenuBarBoard.Item, to index: Int, inHidden: Bool) {
        if inHidden {
            guard let current = hiddenItems.firstIndex(where: { $0.id == item.id }) else { return }
            guard current != index else { return }
            let moved = hiddenItems.remove(at: current)
            hiddenItems.insert(moved, at: min(index, hiddenItems.count))
        } else {
            guard let current = visibleItems.firstIndex(where: { $0.id == item.id }) else { return }
            guard current != index else { return }
            let moved = visibleItems.remove(at: current)
            visibleItems.insert(moved, at: min(index, visibleItems.count))
        }
    }

    override func mouseDown(with event: NSEvent) {
        // 单击即打开应用：双击的第二下不该再触发一次，也不该重播按压动画
        guard event.clickCount <= 1 else {
            pressed = nil
            needsDisplay = true
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        downPoint = point
        pressed = hitSlot(point)
        if pressed == nil {
            // 空白处按下 = 拖面板：画布铺满整个内容区，不把这块让给窗口，
            // isMovableByWindowBackground 就永远轮不到（表现是面板根本拖不动）
            window?.performDrag(with: event)
            return
        }
        if let pressed {
            // 鼠标按下不建立「选中」：选中环只属于键盘导航，拖动里出现一圈强调色是纯噪音
            selectedID = nil
            animator.setPress(pressed.item.id, down: true)
        }
        dragItem = nil
        dragPoint = nil
        dragging = false
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        if bounds.width > 10 { computeGeometry(width: bounds.width) }
        let point = convert(event.locationInWindow, from: nil)
        if !dragging, hypot(point.x - downPoint.x, point.y - downPoint.y) > 6 {
            dragging = true
            dragItem = pressed.item
            dragFromHidden = pressed.inHiddenSection
            // 开始拖动就撤掉按压态：抬起的是幽灵，本体不该还压着
            animator.setPress(pressed.item.id, down: false)
        }
        guard dragging, let item = dragItem else { return }
        dragPoint = point

        // 还在原区：直接换位，给实时反馈
        let targetHidden = point.y < hiddenSectionEnd
        if targetHidden == dragFromHidden {
            moveItem(item, to: indexFor(point, inHidden: targetHidden), inHidden: targetHidden)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let slot = pressed
        let wasDragging = dragging
        let fromHidden = dragFromHidden
        let item = dragItem

        dragItem = nil
        dragPoint = nil
        if let slot { animator.setPress(slot.item.id, down: false) }
        pressed = nil
        dragging = false
        needsDisplay = true

        // 鼠标交互结束就收回选中环：用鼠标不需要「选中」这个概念
        selectedID = nil
        guard let slot else { return }

        if wasDragging, let item {
            let targetHidden = point.y < hiddenSectionEnd
            if targetHidden != fromHidden {
                onToggle?(item)                    // 跨区：搬过去
            } else {
                onReorder?(hiddenItems, visibleItems)   // 同区：只重排
            }
        } else {
            onActivate?(slot.item)                 // 单击 = 打开；搬段只走拖动
        }
    }

    override func resetCursorRects() {
        // 只有格子是热区：标题区、空白区不再显示可点击的手型，避免假承诺
        for slot in slots {
            addCursorRect(slot.rect, cursor: .pointingHand)
        }
    }

    // MARK: - 右键菜单

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let slot = hitSlot(point),
              MenuBarBoard.bundleID(of: slot.item.id) != nil else { return }
        contextItem = slot.item

        // 搬移已有主入口（拖动），右键只留低频、不可替代的项
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: slot.item.inactive ? "从隐藏名单移除" : "打开应用",
                                action: #selector(contextOpen), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "忽略此 App", action: #selector(contextIgnore), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "在访达中显示", action: #selector(contextReveal), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "复制标识", action: #selector(contextCopyID), keyEquivalent: ""))
        menu.items.forEach { $0.target = self }
        // 菜单是独立窗口，弹出期间面板会 resign key：告诉面板这一段不是"点了别处"
        PanelInteraction.beginMenu()
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        PanelInteraction.endMenu()
    }

    @objc private func contextOpen() {
        guard let item = contextItem else { return }
        onActivate?(item)
    }

    @objc private func contextIgnore() {
        guard let item = contextItem else { return }
        onIgnore?(item)
    }

    @objc private func contextReveal() {
        guard let item = contextItem else { return }
        onReveal?(item)
    }

    @objc private func contextCopyID() {
        guard let item = contextItem else { return }
        onCopyID?(item)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let id = hitSlot(point)?.item.id
        guard id != hoveredID else { return }
        animator.setHover(hoveredID, on: false)
        animator.setHover(id, on: true)
        hoveredID = id
    }

    override func mouseExited(with event: NSEvent) {
        animator.setHover(hoveredID, on: false)
        hoveredID = nil
    }

    @objc(view:stringForToolTip:point:userData:)
    func toolTipText(_ v: NSView, stringForToolTip tag: Int,
                     point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let item = hitSlot(point)?.item else { return "" }
        return item.badge.map { "\(item.name) · \($0) 条未读" } ?? item.name
    }
}

/// 分区板单个条目的无障碍元素：把自定义绘制的格子暴露给 VoiceOver

final class SlotAXElement: NSAccessibilityElement {
    /// VoiceOver / 辅助功能「按下」时真正执行的动作
    var onPress: (() -> Void)?
    /// 「切换分组」自定义动作：鼠标可用拖动替代，键盘/VoiceOver 用户没有拖动可言
    var onMove: (() -> Void)?

    override init() {
        super.init()
        setAccessibilityRole(.button)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let onMove else { return nil }
        return [NSAccessibilityCustomAction(name: "切换分组") {
            onMove()
            return true
        }]
    }
}

