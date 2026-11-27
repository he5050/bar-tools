import AppKit

/// 菜单栏入口图标：沿用应用图标的语言——一个窗口轮廓，标题栏上用三个点代表被收进去的图标。
/// 用 template 绘制（isTemplate = true），跟随明暗模式自动反色，不需要两套资源。
enum StatusBarGlyph {
    /// 18pt 基准下的图形，按需缩放到实际 pointSize 并出 3x 位图
    static func image(pointSize: CGFloat = 18) -> NSImage {
        let px = Int(pointSize * 3)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return NSImage() }
        rep.size = NSSize(width: pointSize, height: pointSize)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let unit = pointSize / 18.0
        if unit != 1 {
            let transform = NSAffineTransform()
            transform.scale(by: unit)
            transform.concat()
        }
        draw(in: NSSize(width: 18, height: 18))
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: pointSize, height: pointSize))
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }

    /// 在 18×18 坐标系里画：圆角窗口轮廓 + 标题栏分隔线 + 右上三枚圆点
    static func draw(in size: NSSize) {
        NSColor.black.setFill()
        NSColor.black.setStroke()

        // 窗口轮廓
        let outer = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 2.1, width: 15, height: 13.8),
                                 xRadius: 3.2, yRadius: 3.2)
        outer.lineWidth = 1.3
        outer.stroke()

        // 标题栏分隔线
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 1.5, y: 10.9))
        line.line(to: NSPoint(x: 16.5, y: 10.9))
        line.lineWidth = 1.15
        line.stroke()

        // 标题栏上的三个点
        for cx in [10.0, 12.1, 14.2] {
            NSBezierPath(ovalIn: NSRect(x: CGFloat(cx) - 0.95, y: 12.55, width: 1.9, height: 1.9)).fill()
        }
    }
}
