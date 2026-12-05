import AppKit

/// 页脚左侧的拖动抓手：面板本身可以拖背景，但没有视觉提示时用户很难发现。
/// 抓手只负责起拖，真正的移动交给 NSWindow.performDrag。
final class DragGripView: NSView {
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toolTip = "拖动移动面板"
        setAccessibilityLabel("拖动移动面板")
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = Theme.secondary.withAlphaComponent(0.9)
        color.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1.8
        path.lineCapStyle = .round
        let midX = bounds.midX
        for offset in [-5.0, 0.0, 5.0] {
            path.move(to: NSPoint(x: midX - 3.5, y: bounds.midY + offset))
            path.line(to: NSPoint(x: midX + 3.5, y: bounds.midY + offset))
        }
        path.stroke()
    }
}
