import AppKit

final class RowView: NSView {
    let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField?
    private var accessory: NSView?
    private let rowTitle: String
    private let rowSubtitle: String?

    var onClick: (() -> Void)?
    var onDragBegin: ((RowView) -> Void)?
    var onDragMove: ((RowView, NSPoint) -> Void)?
    var onDragEnd: ((RowView) -> Void)?

    private var hovered = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint = NSPoint.zero
    private var dragging = false
    private(set) var isDragging = false

    init(icon: NSImage, title: String, subtitle: String?, accessory: NSView?) {
        self.rowTitle = title
        self.rowSubtitle = subtitle
        self.titleLabel = .label(title, role: .title, color: Theme.primary)
        self.subtitleLabel = subtitle.map { .label($0, role: .body, color: Theme.tertiary) }
        self.accessory = accessory
        super.init(frame: .zero)

        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        if let subtitle { setAccessibilityValue(subtitle) }
        setAccessibilityHelp("点按打开 \(title)")

        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28)
        ])

        let textViews: [NSView] = [titleLabel] + (subtitleLabel.map { [$0] } ?? [])
        let stack = NSStackView(views: textViews)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        if let accessory {
            accessory.translatesAutoresizingMaskIntoConstraints = false
            addSubview(accessory)
            NSLayoutConstraint.activate([
                accessory.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                accessory.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    override func draw(_ dirtyRect: NSRect) {
        if hovered {
            Theme.hoverFill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Theme.cellRadius, yRadius: Theme.cellRadius).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
        hovered = false
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// VoiceOver / 辅助功能触发「按下」= 执行点击
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    // 单击触发动作；拖动交给列表容器处理
    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        dragging = false
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !dragging, hypot(point.x - mouseDownPoint.x, point.y - mouseDownPoint.y) > 6 {
            dragging = true
            isDragging = true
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
            onClick?()
        }
        dragging = false
        isDragging = false
    }
}

/// 简单纵向列表：手动排布行视图，支持按住拖动重排
final class ReorderListView: NSView {
    private(set) var rows: [RowView] = []
    var onRowMove: ((Int, Int) -> Void)?

    private var dragRow: RowView?
    private var dragOriginIndex = 0

    override var isFlipped: Bool { true }

    func setRows(_ newRows: [RowView]) {
        rows.forEach { $0.removeFromSuperview() }
        rows = newRows
        for row in newRows {
            row.onDragBegin = { [weak self] row in self?.beginDrag(row) }
            row.onDragMove = { [weak self] row, point in self?.updateDrag(row, to: point) }
            row.onDragEnd = { [weak self] row in self?.endDrag(row) }
            addSubview(row)
        }
        relayout(animated: false)
        frame.size.height = max(contentHeight, 1)
    }

    var contentHeight: CGFloat {
        guard !rows.isEmpty else { return 1 }
        return CGFloat(rows.count) * Theme.rowStride - 2
    }

    private func relayout(animated: Bool, excluding: RowView? = nil) {
        let changes = {
            for (index, row) in self.rows.enumerated() where row !== excluding {
                row.frame = NSRect(x: 0, y: CGFloat(index) * Theme.rowStride,
                                   width: self.bounds.width, height: Theme.rowHeight)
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

    override func layout() {
        super.layout()
        // 让文档视图宽度始终跟随裁剪区，避免宽度翻倍把行尾控件顶到面板外
        if let clip = superview, abs(clip.bounds.width - bounds.width) > 1 {
            setFrameSize(NSSize(width: clip.bounds.width,
                                height: max(contentHeight, clip.bounds.height)))
            return
        }
        if dragRow == nil {
            relayout(animated: false)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout(animated: false)
    }

    private func beginDrag(_ row: RowView) {
        dragRow = row
        dragOriginIndex = rows.firstIndex(where: { $0 === row }) ?? 0
        addSubview(row, positioned: .above, relativeTo: nil)
        row.wantsLayer = true
        row.layer?.setAffineTransform(CGAffineTransform(scaleX: Motion.dragScale, y: Motion.dragScale))
    }

    private func updateDrag(_ row: RowView, to point: NSPoint) {
        row.frame.origin.y = point.y - Theme.rowHeight / 2

        let target = targetIndex(for: point.y)
        guard let current = rows.firstIndex(where: { $0 === row }), target != current else { return }
        rows.remove(at: current)
        rows.insert(row, at: target)
        relayout(animated: true, excluding: row)
    }

    private func endDrag(_ row: RowView) {
        row.layer?.setAffineTransform(.identity)
        relayout(animated: true)
        guard let index = rows.firstIndex(where: { $0 === row }) else { return }
        if index != dragOriginIndex {
            onRowMove?(dragOriginIndex, index)
        }
        dragRow = nil
    }

    private func targetIndex(for y: CGFloat) -> Int {
        let raw = Int((y + Theme.rowHeight / 2) / Theme.rowStride)
        return min(max(raw, 0), max(rows.count - 1, 0))
    }
}
