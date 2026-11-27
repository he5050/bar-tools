import AppKit
import ApplicationServices

/// 菜单栏图标无法通过公开 API 重排，只能模拟鼠标拖拽。
/// 这是唯一在系统版本变化后仍可能生效的通用手段，需要辅助功能权限。
enum StatusItemMover {
    static func apply(target: [MenuBarItemInfo], current: [MenuBarItemInfo]) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard !target.isEmpty, !current.isEmpty else { return false }

        // 当前每个槽位的水平中心，是拖拽的目标落点
        let slots = current.map { $0.frame.midX }.sorted()
        guard slots.count >= target.count else { return false }

        for (index, item) in target.enumerated() {
            drag(item: item, toX: slots[index])
            usleep(80_000)
        }
        return true
    }

    private static func drag(item: MenuBarItemInfo, toX targetX: CGFloat) {
        let start = CGPoint(x: item.frame.midX, y: item.frame.midY)
        let end = CGPoint(x: targetX, y: start.y)
        guard abs(end.x - start.x) > 2 else { return }

        post(.leftMouseDown, at: start)
        usleep(150_000)

        let steps = 16
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y)
            post(.leftMouseDragged, at: point)
            usleep(18_000)
        }

        usleep(60_000)
        post(.leftMouseUp, at: end)
    }

    private static func post(_ type: CGEventType, at point: CGPoint) {
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else { return }
        event.post(tap: .cghidEventTap)
    }
}
