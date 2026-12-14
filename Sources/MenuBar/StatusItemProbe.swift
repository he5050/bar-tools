import AppKit

/// 找出「确实有菜单栏图标、但辅助功能枚举不到」的 App。
///
/// 判据：`NSStatusItem Preferred Position <项名>` 这个键只会由真正创建过 NSStatusItem
/// 的应用写进自己的偏好域（系统在状态项移动/落位时写入）。它比「凡是 accessory 进程
/// 都算」这种宽口径准得多——实测宽口径会把没有菜单栏图标的辅助进程全灌进来。
///
/// 系统进程（com.apple.*：控制中心、Spotlight、Siri、TextInputMenuAgent 等）一律排除，
/// 它们的图标不走第三方白名单，列进面板也没有隐藏途径。
enum StatusItemProbe {
    private static let positionPrefix = "NSStatusItem Preferred Position"

    /// 默认关闭：偏好域里的位置键在状态项被移除后不会跟着删除（腾讯柠檬、豆包浏览器都是这么
    /// 留下的残影），而 AX 又区分不了"没有状态项"和"查询超时"，于是面板会多出点不动的空格子，
    /// 只能靠 knownNoise 手工打补丁。实测当前机器上探测到的候选不是已隐藏的 App 就是这类残影，
    /// 真正的收益接近零，所以默认不启用；确实遇到 AX 完全枚举不到的 App 时再打开这个开关。
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "probeInvisibleStatusItems") as? Bool ?? false
    }

    /// 实测没有菜单栏图标、只是在偏好域里留了位置键的进程（人工校准，不是猜测）
    /// 出现新的误报就在这里补一条——代价是面板多出一个空条目，不会影响菜单栏
    private static let knownNoise: Set<String> = [
        "com.tencent.LemonMonitor",     // 腾讯柠檬：菜单栏显示已被关掉，位置键是历史残留
        "com.bot.pc.doubao.browser"     // 豆包浏览器：从没有独立的菜单栏图标
    ]

    /// 当前运行中、有状态项痕迹但没被 AX 扫到的 App
    /// - Parameter excluding: 已由 AX 枚举到的 bundle id，避免同一枚图标重复出现
    static func bundleIDsWithStatusItemPref(excluding: Set<String>,
                                            includingAXFailures failedBundleIDs: Set<String> = []) -> Set<String> {
        var result: Set<String> = []
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier,
                  bundleID != Bundle.main.bundleIdentifier,
                  !bundleID.hasPrefix("com.apple."),
                  !excluding.contains(bundleID),
                  !knownNoise.contains(bundleID),
                  app.activationPolicy != .prohibited,
                  isEnabled || failedBundleIDs.contains(bundleID) else { continue }
            let hasPositionPreference = hasStatusItemPref(bundleID)
            if shouldProbe(bundleID, probeEnabled: isEnabled,
                           failedBundleIDs: failedBundleIDs,
                           hasPositionPreference: hasPositionPreference) {
                result.insert(bundleID)
            }
        }
        return result
    }

    /// 每个 App 一次 `CFPreferencesCopyMultiple`，是单轮扫描里除 AX 外最贵的一段；
    /// 进程集合变化很小，10s 内直接复用。只在扫描后台队列调用，无需加锁。
    private static var cache: [String: Bool] = [:]
    private static var cacheStamp = Date.distantPast
    private static let ttl: TimeInterval = 10

    /// 该 App 的偏好域里是否有状态项位置记录
    static func hasStatusItemPref(_ bundleID: String) -> Bool {
        if Date().timeIntervalSince(cacheStamp) > ttl {
            cache.removeAll(keepingCapacity: true)
            cacheStamp = Date()
        }
        if let cached = cache[bundleID] { return cached }
        let value = readPrefDomain(bundleID)
        cache[bundleID] = value
        return value
    }

    /// Keep the default probe narrow: only opt in a failed AX target when it also has
    /// a live process and the caller confirms the status-item preference key.
    static func shouldProbe(_ bundleID: String, probeEnabled: Bool,
                            failedBundleIDs: Set<String>, hasPositionPreference: Bool) -> Bool {
        hasPositionPreference && (probeEnabled || failedBundleIDs.contains(bundleID))
    }

    private static func readPrefDomain(_ bundleID: String) -> Bool {
        guard let domain = CFPreferencesCopyMultiple(
            nil,
            bundleID as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? [String: Any] else { return false }
        return domain.keys.contains { $0.hasPrefix(positionPrefix) }
    }
}
