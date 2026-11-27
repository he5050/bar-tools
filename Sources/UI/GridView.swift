import AppKit

/// 图标墙：网格排布、按住拖动可排序、点击启动
final class GridView: NSView {
    struct Cell {
        let entry: ShelfEntry
        let icon: NSImage
    }

    private let columns = 4
    private let cellHeight: CGFloat = 92
    private let gap: CGFloat = 8

    private var cells: [Cell] = []
    private var views: [IconCell] = []
    private var dragView: IconCell?
    private var dragOriginIndex = 0
    private weak var dragContainer: NSView?

    var onSelect: ((ShelfEntry) -> Void)?
    var onRemove: ((ShelfEntry) -> Void)?
    /// 只读展示时（如铺出「已收起的 App」）不显示每格的删除按钮
    var showsRemoveButton = true
    var onReorder: ((Int, Int) -> Void)?

    override var isFlipped: Bool { true }

    var contentHeight: CGFloat {
        let rows = Int(ceil(Double(cells.count) / Double(columns)))
        guard rows > 0 else { return 1 }
        return CGFloat(rows) * cellHeight + CGFloat(rows - 1) * gap
    }

    private var cellWidth: CGFloat {
        let usable = bounds.width - CGFloat(columns - 1) * gap
        return floor(usable / CGFloat(columns))
    }

    func setCells(_ newCells: [Cell]) {
        views.forEach { $0.removeFromSuperview() }
        cells = newCells
        views = newCells.map { cell in
            let view = IconCell(entry: cell.entry, icon: cell.icon)
            view.showsRemove = showsRemoveButton
            view.onActivate = { [weak self] in self?.onSelect?(cell.entry) }
            view.onRemove = { [weak self] in self?.onRemove?(cell.entry) }
            view.onDragBegin = { [weak self] v in self?.beginDrag(v) }
            view.onDragMove = { [weak self] v, p in self?.updateDrag(v, to: p) }
            view.onDragEnd = { [weak self] v in self?.endDrag(v) }
            addSubview(view)
            return view
        }
        relayout(animated: false)
        frame.size.height = max(contentHeight, 1)
    }

    override func layout() {
        super.layout()
        if let clip = superview, abs(clip.bounds.width - bounds.width) > 1 {
            setFrameSize(NSSize(width: clip.bounds.width, height: max(contentHeight, clip.bounds.height)))
            return
        }
        if dragView == nil { relayout(animated: false) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout(animated: false)
    }

    private func frame(for index: Int) -> NSRect {
        let col = index % columns
        let row = index / columns
        return NSRect(
            x: CGFloat(col) * (cellWidth + gap),
            y: CGFloat(row) * (cellHeight + gap),
            width: cellWidth,
            height: cellHeight
        )
    }

    private func relayout(animated: Bool, excluding: NSView? = nil) {
        let changes = {
            for (index, view) in self.views.enumerated() where view !== excluding {
                view.frame = self.frame(for: index)
            }
        }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.spring
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                changes()
            }
        } else {
            changes()
        }
    }

    // MARK: - 拖动排序

    private func beginDrag(_ view: IconCell) {
        dragView = view
        dragOriginIndex = views.firstIndex(where: { $0 === view }) ?? 0
        addSubview(view, positioned: .above, relativeTo: nil)
        dragContainer = superview
        // 抓起轻微放大，给出「拿起来」的碰撞反馈
        view.wantsLayer = true
        view.layer?.setAffineTransform(CGAffineTransform(scaleX: Motion.dragScale, y: Motion.dragScale))
    }

    private func updateDrag(_ view: IconCell, to point: NSPoint) {
        view.frame = NSRect(x: point.x - cellWidth / 2, y: point.y - cellHeight / 2,
                            width: cellWidth, height: cellHeight)

        guard let current = views.firstIndex(where: { $0 === view }) else { return }
        let target = targetIndex(for: point)
        guard target != current else { return }

        views.remove(at: current)
        views.insert(view, at: target)

        // 同步数据源，保证松手后顺序与 Store 一致
        let cell = cells.remove(at: current)
        cells.insert(cell, at: target)
        relayout(animated: true, excluding: view)
    }

    private func endDrag(_ view: IconCell) {
        view.layer?.setAffineTransform(.identity)
        relayout(animated: true)
        guard let index = views.firstIndex(where: { $0 === view }) else { return }
        if index != dragOriginIndex {
            onReorder?(dragOriginIndex, index)
        }
        dragView = nil
        dragContainer = nil
    }

    private func targetIndex(for point: NSPoint) -> Int {
        guard cellWidth > 0 else { return 0 }
        let col = Int(floor(point.x / (cellWidth + gap)))
        let row = Int(floor(point.y / (cellHeight + gap)))
        let clampedCol = min(max(col, 0), columns - 1)
        let clampedRow = min(max(row, 0), max(cells.count / columns + 1, 0))
        let index = clampedRow * columns + clampedCol
        return min(max(index, 0), max(cells.count - 1, 0))
    }
}

/// 单个图标格子：大图标 + 名称，悬停高亮，右键/悬停显示移除
final class IconCell: NSView {
    private let entry: ShelfEntry
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let removeButton = NSButton()
    private let titleLabel = NSTextField(labelWithString: "")

    var onActivate: (() -> Void)?
    var onRemove: (() -> Void)?
    var showsRemove = true
    var onDragBegin: ((IconCell) -> Void)?
    var onDragMove: ((IconCell, NSPoint) -> Void)?
    var onDragEnd: ((IconCell) -> Void)?

    private var hovered = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint = NSPoint.zero
    private var dragging = false

    init(entry: ShelfEntry, icon: NSImage) {
        self.entry = entry
        super.init(frame: .zero)

        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        nameLabel.stringValue = entry.name
        nameLabel.font = Theme.font(12)
        nameLabel.textColor = Theme.secondary
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 2
        nameLabel.cell?.wraps = true
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(nameLabel)

        let symbol = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil) ?? NSImage()
        symbol.isTemplate = true
        removeButton.image = symbol
        removeButton.isBordered = false
        removeButton.imageScaling = .scaleProportionallyDown
        removeButton.contentTintColor = Theme.tertiary
        removeButton.target = self
        removeButton.action = #selector(removeTapped)
        removeButton.isHidden = true
        removeButton.setAccessibilityLabel("移除 \(entry.name)")
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(removeButton)

        _ = titleLabel

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 40),
            iconView.heightAnchor.constraint(equalToConstant: 40),

            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 6),
            nameLabel.heightAnchor.constraint(equalToConstant: 30),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),

            removeButton.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            removeButton.widthAnchor.constraint(equalToConstant: 16),
            removeButton.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    override func draw(_ dirtyRect: NSRect) {
        if hovered {
            Theme.hoverFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        trackingArea = area
        hovered = false
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        removeButton.isHidden = !showsRemove
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        removeButton.isHidden = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc private func removeTapped() {
        onRemove?()
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !dragging, hypot(point.x - mouseDownPoint.x, point.y - mouseDownPoint.y) > 8 {
            dragging = true
            hovered = false
            onDragBegin?(self)
        }
        guard dragging, let superview else { return }
        onDragMove?(self, superview.convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        if dragging {
            onDragEnd?(self)
        } else {
            onActivate?()
        }
        dragging = false
    }
}
