import Foundation

/// 系统菜单栏项与 `allowedSystemItems` 索引的对应关系。
///
/// 索引含义没有任何公开文档，下表是在 macOS 27.2.1 上逐项实测得到的：
/// 只放行单个索引时观察菜单栏，确认 0=电池、2=时间、5=音量、6=Wi-Fi、8=控制中心。
/// 其余索引不对外暴露（放行到底，避免误伤蓝牙/屏幕镜像等）。
enum SystemMenuBarCatalog {
    struct Item {
        let index: Int
        let name: String
        let symbol: String
    }

    static let items: [Item] = [
        Item(index: 0, name: "电池", symbol: "battery.100"),
        Item(index: 2, name: "时间", symbol: "clock"),
        Item(index: 5, name: "音量", symbol: "speaker.wave.2"),
        Item(index: 6, name: "Wi-Fi", symbol: "wifi"),
        Item(index: 8, name: "控制中心", symbol: "switch.2")
    ]

    /// 索引含义是逐项实测出来的；只在验证过的 macOS 版本上允许隐藏，避免系统更新后藏错图标
    static var indexMappingVerified: Bool {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion == 27 && v.minorVersion == 2
    }

    /// 系统项 + 走偏好域开关的那几项（索引 100+）
    static var allItems: [Item] {
        items + MenuBarExtras.all.map { Item(index: $0.index, name: $0.name, symbol: $0.symbol) }
    }

    static func item(for index: Int) -> Item? {
        allItems.first { $0.index == index }
    }
}
