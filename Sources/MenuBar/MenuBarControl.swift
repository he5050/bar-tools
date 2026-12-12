import AppKit

/// 面板里每个条目对应哪一种控制手段。新增图标时只在这里登记一次，不再各写一套分支。
enum MenuBarControl {
    /// 三方 App：白名单按 bundle 整体隐藏（AX 能枚举 / 不能枚举都走这条）
    case bundleID(String)
    /// 系统固定项：白名单按索引隐藏
    case systemIndex(Int)
    /// 系统 agent 自有项：写偏好 + 重启 agent（不参与白名单）
    case preference(MenuBarExtra)
}

enum MenuBarControls {
    /// 面板条目 id → 控制手段。id 形如 `app:com.tencent.qq` / `sys:8` / `sys:100`
    static func control(forEntryID id: String) -> MenuBarControl? {
        if id.hasPrefix("app:") {
            let bundleID = String(id.dropFirst("app:".count))
            return bundleID.isEmpty ? nil : .bundleID(bundleID)
        }
        guard id.hasPrefix("sys:"), let index = Int(id.dropFirst("sys:".count)) else { return nil }
        if let extra = MenuBarExtras.extra(for: index) { return .preference(extra) }
        return .systemIndex(index)
    }

    /// 该条目当前能不能被控制。偏好项跟私有框架无关，白名单项才要求断言可用。
    static func isControllable(entryID id: String) -> Bool {
        switch control(forEntryID: id) {
        case .preference: return true
        case .bundleID: return MenuBarHider.shared.isAvailable
        case .systemIndex: return MenuBarHider.shared.assessmentAvailable
        case .none: return false
        }
    }

    static func isControllable(systemIndex index: Int) -> Bool {
        if index < 100, !SystemMenuBarCatalog.indexMappingVerified { return false }
        return isControllable(entryID: "sys:\(index)")
    }

    static func isControllable(bundleID: String) -> Bool {
        isControllable(entryID: "app:\(bundleID)")
    }

    /// 唯一写入入口：偏好项先对齐，白名单再断言。返回菜单栏是否处于收起态。
    @discardableResult
    static func apply(hiddenApps: Set<String>, hiddenSystemItems: Set<Int>) -> Bool {
        // 偏好项与断言无关，框架不可用时也要照常生效
        MenuBarExtras.apply(hidden: hiddenSystemItems)
        guard MenuBarHider.shared.isAvailable else { return false }
        if hiddenApps.isEmpty && hiddenSystemItems.isEmpty {
            MenuBarHider.shared.expand()
            return false
        }
        return MenuBarHider.shared.collapse(hiding: hiddenApps, systemItems: hiddenSystemItems)
    }
}
