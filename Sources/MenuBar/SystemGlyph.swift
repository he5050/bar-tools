import AppKit
import IOKit.ps

/// 系统菜单栏项在面板里的图标。
///
/// 关键点：`NSImage(systemSymbolName:)` 拿到的图不是正方形画布，
/// 直接 `draw(in:)` 到一个 30×30 的方框里会被横向/纵向拉伸（电池变方块、Wi-Fi 变扁）。
/// 这里统一用 `SymbolConfiguration` 定字号，再按原始宽高比等比装箱，保证不变形。
enum SystemGlyph {

    static func image(for entry: SystemMenuBarCatalog.Item, box: CGFloat = 30) -> NSImage {
        if entry.index == 2 {
            return clockImage(box: box)
        }
        return symbolImage(symbolName(for: entry), box: box)
    }

    // MARK: - 电池

    private struct Battery {
        let percent: Int
        let charging: Bool
    }

    private static func battery() -> Battery? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in list {
            guard let raw = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue(),
                  let info = raw as? [String: Any],
                  let current = info[kIOPSCurrentCapacityKey] as? Int,
                  let maxCapacity = info[kIOPSMaxCapacityKey] as? Int,
                  maxCapacity > 0
            else { continue }
            let percent = Int((Double(current) / Double(maxCapacity) * 100).rounded())
            let charging = info[kIOPSIsChargingKey] as? Bool ?? false
            return Battery(percent: percent, charging: charging)
        }
        return nil
    }

    private static func batterySymbolName() -> String {
        guard let state = battery() else { return "battery.100percent" }
        if state.charging { return "battery.100percent.bolt" }
        switch state.percent {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75"
        case 38...: return "battery.50"
        case 13...: return "battery.25"
        default:    return "battery.0percent"
        }
    }

    // MARK: - 其它系统项

    private static func symbolName(for entry: SystemMenuBarCatalog.Item) -> String {
        switch entry.index {
        case 0: return batterySymbolName()
        case 5: return "speaker.wave.3"
        case 6: return "wifi"
        case 8: return "switch.2"
        default: return entry.symbol
        }
    }

    // MARK: - 时间（菜单栏上是文字，不是钟表）

    private static func clockImage(box: CGFloat) -> NSImage {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm"
        let text = formatter.string(from: Date())

        let image = NSImage(size: NSSize(width: box, height: box))
        image.lockFocus()
        let font = NSFont.monospacedDigitSystemFont(ofSize: box * 0.34, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: (box - size.width) / 2,
                                            y: (box - size.height) / 2 + 1),
                                withAttributes: attrs)
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    // MARK: - 等比装箱

    private static func symbolImage(_ name: String, box: CGFloat) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: box * 0.78, weight: .semibold)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        else { return NSImage(size: NSSize(width: box, height: box)) }

        let source = symbol.size
        let scale = min(box / max(source.width, 1), box / max(source.height, 1)) * 1.0
        let target = NSRect(x: (box - source.width * scale) / 2,
                            y: (box - source.height * scale) / 2,
                            width: source.width * scale,
                            height: source.height * scale)

        let image = NSImage(size: NSSize(width: box, height: box))
        image.lockFocus()
        symbol.isTemplate = true
        NSColor.black.set()
        symbol.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
        image.unlockFocus()
        image.isTemplate = true
        return image
    }
}
