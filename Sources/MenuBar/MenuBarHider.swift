import AppKit
import Darwin

/// macOS 27 上通过私有框架 `MenuBarClientCore` 的"评估模式白名单"隐藏菜单栏图标。
///
/// 原理：给系统一份"允许画图标的 App 名单"，名单外的 App 系统直接不画。
/// 因此能力上限是**按 App 整体隐藏**：不能逐图标、不能重排、也做不出第二栏。
/// 框架或类缺失时自动降级为不可用（不会崩）。
final class MenuBarHider {
    static let shared = MenuBarHider()

    private let frameworkPath = "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore"

    private var send0: Send0!
    private var send1: Send1!
    private var send2: Send2!
    private var sendV0: SendV0!
    private var sendV2: SendV2!
    private var configurationClass: AnyObject?
    private var assertionClass: AnyObject?
    private var assertion: AnyObject?

    private(set) var isAvailable = false
    private(set) var isCollapsed = false
    private var hiddenBundleIDs: Set<String> = []
    private var hiddenSystemItems: Set<Int> = []

    /// 断言状态变化（供 UI 刷新）
    var onStateChange: (() -> Void)?

    private typealias Send0 = @convention(c) (AnyObject, Selector) -> AnyObject
    private typealias Send1 = @convention(c) (AnyObject, Selector, AnyObject) -> AnyObject
    private typealias Send2 = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> AnyObject
    private typealias SendV0 = @convention(c) (AnyObject, Selector) -> Void
    private typealias SendV2 = @convention(c) (AnyObject, Selector, AnyObject, AnyObject?) -> Void

    private init() {
        load()
    }

    // MARK: - 加载

    private func load() {
        guard dlopen(frameworkPath, RTLD_NOW) != nil,
              let msgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2)!, "objc_msgSend"),
              let cfg = NSClassFromString("MBAssessmentModeConfiguration"),
              let asr = NSClassFromString("MBAssessmentModeAssertion")
        else {
            isAvailable = false
            return
        }
        send0 = unsafeBitCast(msgSend, to: Send0.self)
        send1 = unsafeBitCast(msgSend, to: Send1.self)
        send2 = unsafeBitCast(msgSend, to: Send2.self)
        sendV0 = unsafeBitCast(msgSend, to: SendV0.self)
        sendV2 = unsafeBitCast(msgSend, to: SendV2.self)
        configurationClass = cfg
        assertionClass = asr
        isAvailable = true
        // 同步建好清单（实测 ~60ms / 140 个 App）：第一次断言就得用全量名单，
        // 否则这期间启动的 App 状态项会被系统拒掉，之后补不回来
        installedBundleIDs = Self.scanInstalledApps()
        lastInventoryRefresh = Date()
    }

    // MARK: - 名单来源

    /// 已安装 App 的 bundle id 全集。
    /// 白名单必须在 App 启动、创建状态项之前就包含它：状态项一旦在"未放行"状态下创建，
    /// 之后再把 bundle id 加进名单也不会补画（实测窗口停在 (0,0,w,0)），面板也就永远扫不到。
    /// 所以名单不能只取"当前正在运行的 App"，得取"所有可能启动的 App"。
    private var installedBundleIDs: Set<String> = []
    private var lastInventoryRefresh = Date.distantPast
    /// 绕过节流的强制刷新也要限频：一次启动会连着起好几个 helper
    private var lastForcedInventory = Date.distantPast
    private let inventoryQueue = DispatchQueue(label: "bartools.hider.inventory", qos: .utility)

    private static func scanInstalledApps() -> Set<String> {
        let started = Date()
        let fm = FileManager.default
        let home = NSHomeDirectory()
        // 用户真实会放 App 的地方都要覆盖：只扫 /Applications 与 ~/Applications 时，
        // 从下载目录、桌面、外接盘直接启动的 App 永远进不了白名单，状态项会被压成 0 高。
        // maxDepth 给用户目录封顶：桌面/下载里常有巨大的工程目录，整棵递归实测要 20s，
        // 启动会卡在菜单栏图标出现之前；App 一般就在这两层内。
        var roots: [(url: URL, maxDepth: Int)] = [
            (URL(fileURLWithPath: "/Applications"), .max),
            (URL(fileURLWithPath: "/System/Applications"), .max),
            (URL(fileURLWithPath: "/System/Library/CoreServices/Applications"), .max),
            (URL(fileURLWithPath: home + "/Applications"), 3),
            (URL(fileURLWithPath: home + "/Downloads"), 2),
            (URL(fileURLWithPath: home + "/Desktop"), 2)
        ]
        // 外接盘只看卷根和卷内 Applications 一层：整盘递归会在备份盘/素材盘上扫很久
        let volumeKeys: [URLResourceKey] = [.volumeIsLocalKey]
        for volume in fm.mountedVolumeURLs(includingResourceValuesForKeys: volumeKeys,
                                           options: [.skipHiddenVolumes]) ?? [] where volume.path != "/" {
            let local = (try? volume.resourceValues(forKeys: Set(volumeKeys)))?.volumeIsLocal ?? false
            guard local else { continue }
            roots.append((volume, 1))
            roots.append((volume.appendingPathComponent("Applications"), 1))
        }

        var ids = Set<String>()
        for root in roots {
            let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
            guard let walker = fm.enumerator(at: root.url,
                                             includingPropertiesForKeys: [.isDirectoryKey],
                                             options: options) else { continue }
            let baseDepth = root.url.pathComponents.count
            for case let url as URL in walker {
                let depth = url.pathComponents.count - baseDepth
                if depth >= root.maxDepth,
                   (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    walker.skipDescendants()
                }
                guard url.pathExtension == "app" else { continue }
                if let id = Bundle(url: url)?.bundleIdentifier { ids.insert(id) }
            }
        }
        btlog(String(format: "hider scan %.0fms apps=%d", Date().timeIntervalSince(started) * 1000, ids.count))
        return ids
    }

    private func refreshInventory(force: Bool = false) {
        // 磁盘清单变化很慢，启动一批 App 时不必每次都重扫
        guard force || Date().timeIntervalSince(lastInventoryRefresh) > 60 else { return }
        lastInventoryRefresh = Date()
        inventoryQueue.async { [weak self] in
            let ids = Self.scanInstalledApps()
            DispatchQueue.main.async {
                guard let self, ids != self.installedBundleIDs else { return }
                self.installedBundleIDs = ids
                btlog("hider inventory \(ids.count) apps")
                // 新装了 App：立刻把它并进现有名单，别等下次用户点选
                if self.isCollapsed { self.rebuildAssertion() }
            }
        }
    }

    /// 运行集合变了就刷一次磁盘清单（新装/卸载后名单要跟着变，变了会重算断言）。
    /// 由 Store 的运行集合轮询驱动（NSWorkspace 启停通知在本机收不到，别指望它）。
    func syncRunningApps() {
        guard isAvailable else { return }
        // 白名单必须在这个 App 创建状态项之前就包含它，否则图标会被系统压成 0 高、事后补名单也不补画。
        // "运行中但清单里没有"就是清单过期的信号（典型：装完立刻启动，正好撞上 60s 节流），
        // 这时必须绕过节流重扫。系统自带 helper 不在四个安装目录里，排除掉免得每次启动都扫盘。
        // 只把"独立 App"当成清单外信号：Chrome / 微信 / 豆包都会拉起一堆内嵌 helper，
        // 它们既不会创建菜单栏图标，也不在四个安装目录里；把它们算进来会导致每次开网页、
        // 每次收消息都重建断言、整条菜单栏闪一下。
        let unknown = Set(NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard let id = app.bundleIdentifier, !id.hasPrefix("com.apple.") else { return nil }
            guard app.activationPolicy != .prohibited else { return nil }
            if let path = app.bundleURL?.path, path.contains(".app/Contents/") { return nil }
            return installedBundleIDs.contains(id) ? nil : id
        })
        let force = !unknown.isEmpty && Date().timeIntervalSince(lastForcedInventory) > 5
        if force { lastForcedInventory = Date() }
        refreshInventory(force: force)
    }

    // MARK: - 收起 / 展开

    /// 收起：hidden 里的 App 不再画图标，hiddenSystem 里的系统项也不再画
    @discardableResult
    func collapse(hiding hidden: Set<String>, systemItems hiddenSystem: Set<Int> = []) -> Bool {
        guard isAvailable else { return false }
        // 集合没变就别重建断言：每次 rebuild 都要先撤旧断言，撤的一瞬间所有已隐藏图标
        // 会重新画出来再消失（整条菜单栏闪一下）。扫描后的对齐、重复点同一项都会走到这里
        if isCollapsed, hidden == hiddenBundleIDs, hiddenSystem == hiddenSystemItems {
            return true
        }
        hiddenBundleIDs = hidden
        hiddenSystemItems = hiddenSystem
        rebuildAssertion()
        onStateChange?()
        return isCollapsed
    }

    /// 上一次真正生效（激活成功）的隐藏集合：断言激活失败时按它回滚，面板不至于和菜单栏对不上
    private(set) var appliedApps: Set<String> = []
    private(set) var appliedSystemItems: Set<Int> = []
    /// 是否至少成功激活过一次。首轮就失败时 applied* 还是空集合，
    /// 拿它回滚会把用户的隐藏名单直接清空并落盘
    private(set) var hasEverActivated = false
    /// 激活失败后回调：Store 用它把 hiddenApps / hiddenSystemItems 退回 applied 并提示
    var onAssertionFailure: (() -> Void)?

    func expand() {
        if let assertion {
            sendV0(assertion, NSSelectorFromString("invalidate"))
        }
        assertion = nil
        isCollapsed = false
        onStateChange?()
    }

    // MARK: - 断言

    private func rebuildAssertion() {
        expandWithoutNotify()
        isCollapsed = false
        guard let config = makeConfiguration() else { return }
        guard let cls = assertionClass else { return }
        let alloced = send0(cls, NSSelectorFromString("alloc"))
        let fresh = send1(alloced, NSSelectorFromString("init"), config)
        assertion = fresh
        isCollapsed = true

        let handler: @convention(block) (AnyObject?) -> Void = { [weak self] error in
            guard let self else { return }
            DispatchQueue.main.async {
                if error == nil {
                    self.appliedApps = self.hiddenBundleIDs
                    self.appliedSystemItems = self.hiddenSystemItems
                    self.hasEverActivated = true
                    return
                }
                // 激活失败：撤销并回滚到上一次生效的集合，避免系统处于半隐藏状态、
                // 面板却还写着"隐藏 N"。从没成功过时 applied* 是空集合，不能拿来回滚
                if self.hasEverActivated {
                    self.hiddenBundleIDs = self.appliedApps
                    self.hiddenSystemItems = self.appliedSystemItems
                }
                self.expand()
                self.onAssertionFailure?()
                NSLog("BarTools: 隐藏断言激活失败，已回滚")
            }
        }
        sendV2(fresh, NSSelectorFromString("activateWithConfiguration:completionHandler:"),
               config, unsafeBitCast(handler, to: AnyObject.self))
    }

    private func expandWithoutNotify() {
        if let assertion {
            sendV0(assertion, NSSelectorFromString("invalidate"))
        }
        assertion = nil
    }

    /// 白名单 = 未被隐藏的系统项 + 所有已安装 / 正在运行的 App（去掉隐藏名单）+ 自己。
    /// 关键：已安装这一层必须带上。只给"正在运行"的话，之后启动的 App 状态项一创建就被
    /// 系统拒掉，面板里永远不出现（再放宽名单也不会补画）。
    private func makeConfiguration() -> AnyObject? {
        guard let cls = configurationClass else { return nil }
        // 0...255 必须整段放行：只放行「目录里那 5 个」会把蓝牙、屏幕镜像之类一并藏掉。
        // 这里只做一件事——把用户隐藏的索引和 100+ 的保留索引排除在放行名单外。
        let systemItems: [NSNumber] = (0...255)
            .filter { !hiddenSystemItems.contains($0) && !MenuBarExtras.indices.contains($0) }
            .map { NSNumber(value: $0) }

        var allowed = installedBundleIDs
        allowed.formUnion(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        allowed.subtract(hiddenBundleIDs)
        if let own = Bundle.main.bundleIdentifier { allowed.insert(own) }

        let bundles: [NSString] = allowed.sorted().map { $0 as NSString }

        let alloced = send0(cls, NSSelectorFromString("alloc"))
        return send2(alloced,
                     NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:"),
                     systemItems as NSArray, bundles as NSArray)
    }
}
