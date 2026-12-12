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
    private var assertionGeneration = 0
    private var clockClickBridge: NotificationCenterClickBridge?
    private var clockInteractionSuspended = false
    private let nativeAllowList = MenuBarNativeAllowList27()
    private var usingNativeAllowList = false
    private var restoreNativeAllowListAfterAssertion = false
    private(set) var nativeHiddenBundleIDs: Set<String> = []

    private(set) var isAvailable = false
    private(set) var assessmentAvailable = false
    private(set) var isCollapsed = false
    private var hiddenBundleIDs: Set<String> = []
    private var hiddenSystemItems: Set<Int> = []
    /// 不在磁盘扫描根里、但已经启动过的 App：willLaunch/didLaunch 或运行集合发现后加入。
    /// 白名单必须在状态项创建前包含它，所以这里不走 60s 的磁盘清单节流。
    private var launchedBundleIDs: Set<String> = []
    /// 本机收不到 NSWorkspace 启停通知：收起时用轻量轮询盯住新进程，
    /// 在它创建状态项前把 bundle id 补进白名单。只在收起态运行。
    private var launchWatch: DispatchSourceTimer?
    private var seenPIDs: Set<pid_t> = []
    private var pendingAllowRebuild: DispatchWorkItem?

    /// 断言状态变化（供 UI 刷新）
    var onStateChange: (() -> Void)?

    private typealias Send0 = @convention(c) (AnyObject, Selector) -> AnyObject
    private typealias Send1 = @convention(c) (AnyObject, Selector, AnyObject) -> AnyObject
    private typealias Send2 = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> AnyObject
    private typealias SendV0 = @convention(c) (AnyObject, Selector) -> Void
    private typealias SendV2 = @convention(c) (AnyObject, Selector, AnyObject, AnyObject?) -> Void

    private init() {
        load()
        // 原生开关不依赖评估模式；框架不可用时仍可管理第三方 App。
        let nativeAvailable = nativeAllowList.isAvailable
        btlog("hider native allow-list available=\(nativeAvailable)")
        if nativeAvailable { isAvailable = true }
    }

    // MARK: - 加载

    private func load() {
        guard dlopen(frameworkPath, RTLD_NOW) != nil,
              let msgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2)!, "objc_msgSend"),
              let cfg = NSClassFromString("MBAssessmentModeConfiguration"),
              let asr = NSClassFromString("MBAssessmentModeAssertion"),
              class_getInstanceMethod(cfg, NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")) != nil,
              class_getInstanceMethod(asr, NSSelectorFromString("activateWithConfiguration:completionHandler:")) != nil,
              class_getInstanceMethod(asr, NSSelectorFromString("invalidate")) != nil
        else {
            // 私有方法改名/签名变化时降级为不可用，绝不在 objc_msgSend 里直接崩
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
        assessmentAvailable = true
        // 同步建好清单（实测 ~60ms / 140 个 App）：第一次断言就得用全量名单，
        // 否则这期间启动的 App 状态项会被系统拒掉，之后补不回来
        installedBundleIDs = Self.scanInstalledApps()
        lastInventoryRefresh = Date()
        observeAppLaunches()
        startInventoryWatcher()
    }

    /// 启动前/启动时把 bundle 加进白名单：状态项一旦在未放行状态下创建，
    /// 事后补名单不会补画，所以能提前一秒是一秒。
    private func observeAppLaunches() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                self?.registerLaunchedApp(from: note)
            }
        }
    }

    private func registerLaunchedApp(from note: Notification) {
        guard isAvailable else { return }
        let keys = note.userInfo?.keys.map { "\($0)" }.sorted().joined(separator: ",") ?? "nil"
        btlog("hider launch note \(note.name.rawValue) keys=\(keys)")
        let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            ?? (note.userInfo?["NSWorkspaceApplicationKey"] as? NSRunningApplication)
        // 本机通知里 NSWorkspaceApplicationKey 经常不是 NSRunningApplication，
        // 但 NSApplicationBundleIdentifier 一直有；优先用这个字符串，别猜对象类型。
        // willLaunch 有时既没有 NSRunningApplication，也没有 NSApplicationBundleIdentifier，
        // 但一定带 NSApplicationPath；从路径读 bundle id，才能赶在状态项创建前放行。
        let pathID = (note.userInfo?["NSApplicationPath"] as? String)
            .flatMap { Bundle(path: $0)?.bundleIdentifier }
        let bundleID = (note.userInfo?["NSApplicationBundleIdentifier"] as? String)
            ?? app?.bundleIdentifier
            ?? app?.bundleURL.flatMap { Bundle(url: $0)?.bundleIdentifier }
            ?? pathID
        guard let bundleID, !bundleID.isEmpty,
              !installedBundleIDs.contains(bundleID),
              !launchedBundleIDs.contains(bundleID) else { return }
        launchedBundleIDs.insert(bundleID)
        btlog("hider launch allow \(bundleID)")
        if isCollapsed { rebuildAssertion() }
    }

    // MARK: - 名单来源

    /// 已安装 App 的 bundle id 全集。
    /// 白名单必须在 App 启动、创建状态项之前就包含它：状态项一旦在"未放行"状态下创建，
    /// 之后再把 bundle id 加进名单也不会补画（实测窗口停在 (0,0,w,0)），面板也就永远扫不到。
    /// 所以名单不能只取"当前正在运行的 App"，得取"所有可能启动的 App"。
    private var installedBundleIDs: Set<String> = []
    private var lastInventoryRefresh = Date.distantPast
    private let inventoryQueue = DispatchQueue(label: "bartools.hider.inventory", qos: .utility)
    private var inventoryWatchers: [DispatchSourceFileSystemObject] = []
    private var inventoryRefreshWork: DispatchWorkItem?

    /// 用 Spotlight 元数据取全盘 App 清单：只读索引，覆盖 Desktop/Downloads/外接盘，
    /// 0.2s 左右返回，不需要递归列目录，也不会触发 TCC 的全盘授权框。
    private static func spotlightAppBundleIDs() -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["kMDItemContentType == 'com.apple.application-bundle'"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8) else { return [] }
            var ids = Set<String>()
            for line in text.split(separator: "\n") {
                let path = String(line)
                guard path.hasSuffix(".app"),
                      let id = Bundle(path: path)?.bundleIdentifier else { continue }
                ids.insert(id)
            }
            return ids
        } catch {
            return []
        }
    }

    private static func scanInstalledApps() -> Set<String> {
        let started = Date()
        let fm = FileManager.default
        let home = NSHomeDirectory()
        // Spotlight 索引覆盖 Desktop/Downloads/外接盘，而且是按索引读，不会像递归
        // 遍历 Desktop 那样踩 TCC、也不会把启动拖到 20s；先拿它做全量底稿。
        var ids = spotlightAppBundleIDs()
        let spotlightCount = ids.count
        // 桌面/下载受 TCC 保护，而且深度递归会把启动拖到 20s；不在启动时扫。
        // 这些目录里的 App 由 Spotlight 索引、willLaunch/didLaunch 和运行集合动态加入白名单。
        var roots: [(url: URL, maxDepth: Int)] = [
            (URL(fileURLWithPath: "/Applications"), .max),
            (URL(fileURLWithPath: "/System/Applications"), .max),
            (URL(fileURLWithPath: "/System/Library/CoreServices/Applications"), .max),
            (URL(fileURLWithPath: home + "/Applications"), 3),
            // /tmp 不是 TCC 保护目录；开发/解压后直接运行的 .app 常在这里。
            // 只扫三层，避免 build 目录里的嵌套产物无限展开。
            (URL(fileURLWithPath: "/private/tmp"), 3),
            (URL(fileURLWithPath: "/Users/Shared"), 3)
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
        btlog(String(format: "hider scan %.0fms apps=%d spotlight=%d", Date().timeIntervalSince(started) * 1000, ids.count, spotlightCount))
        return ids
    }

    private func refreshInventory(force: Bool = false) {
        // 磁盘清单变化很慢，启动一批 App 时不必每次都重扫；文件事件触发时强制重扫
        if !force, Date().timeIntervalSince(lastInventoryRefresh) <= 60 { return }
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

    /// 新装/拖入 App 时 Spotlight 索引通常几秒内就更新；监听常见目录能让名单
    /// 在用户点开之前刷新，而不是等 60s 的节流窗口。
    private func startInventoryWatcher() {
        let paths = ["/Applications", "/System/Applications",
                     NSHomeDirectory() + "/Applications",
                     NSHomeDirectory() + "/Desktop",
                     NSHomeDirectory() + "/Downloads"]
        for path in paths {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete],
                queue: inventoryQueue
            )
            source.setEventHandler { [weak self] in self?.scheduleInventoryRefresh() }
            source.setCancelHandler { close(fd) }
            source.resume()
            inventoryWatchers.append(source)
        }
    }

    private func scheduleInventoryRefresh() {
        DispatchQueue.main.async { [weak self] in
            self?.inventoryRefreshWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.refreshInventory(force: true) }
            self?.inventoryRefreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        }
    }

    /// 运行集合变了就刷一次磁盘清单（新装/卸载后名单要跟着变，变了会重算断言）。
    /// 由 Store 的运行集合轮询驱动（NSWorkspace 启停通知在本机收不到，别指望它）。
    func syncRunningApps() {
        guard isAvailable else { return }
        if usingNativeAllowList, isCollapsed {
            // 系统在状态项第一次创建后才登记应用；重复应用只写确有变化的字段。
            do { _ = try nativeAllowList.apply(hidden: hiddenBundleIDs) }
            catch { btlog("native menu bar sync failed: \(error.localizedDescription)") }
            return
        }
        // 运行中但磁盘清单没有的独立 App，直接加入运行期白名单；不要因此触发
        // Desktop/Downloads 深扫（TCC + 20s 卡顿的根因）。
        var changed = false
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, !id.hasPrefix("com.apple.") else { continue }
            guard app.activationPolicy != .prohibited else { continue }
            if let path = app.bundleURL?.path, path.contains(".app/Contents/") { continue }
            if !installedBundleIDs.contains(id) && launchedBundleIDs.insert(id).inserted {
                changed = true
            }
        }
        if changed {
            btlog("hider running allow \(launchedBundleIDs.count) extra")
            if isCollapsed { rebuildAssertion() }
        }
        refreshInventory()
    }

    // MARK: - 新进程白名单

    private func startLaunchWatch() {
        guard launchWatch == nil else { return }
        seenPIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // 状态项通常在 applicationDidFinishLaunching 里同步创建；20ms 是能覆盖的折中，
        // 比 2s 的 App 轮询早两个数量级，CPU 只枚举进程表。
        timer.schedule(deadline: .now() + .milliseconds(20),
                       repeating: .milliseconds(20),
                       leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.pollNewApps() }
        timer.resume()
        launchWatch = timer
    }

    private func stopLaunchWatch() {
        launchWatch?.cancel()
        launchWatch = nil
        seenPIDs.removeAll()
    }

    private func pollNewApps() {
        guard !clockInteractionSuspended else { return }
        guard isAvailable, isCollapsed else {
            stopLaunchWatch()
            return
        }
        var changed = false
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard seenPIDs.insert(pid).inserted else { continue }
            guard let id = app.bundleIdentifier, !id.isEmpty,
                  !id.hasPrefix("com.apple."),
                  app.activationPolicy != .prohibited else { continue }
            if let path = app.bundleURL?.path, path.contains(".app/Contents/") { continue }
            if !installedBundleIDs.contains(id), launchedBundleIDs.insert(id).inserted {
                changed = true
                btlog("hider launch allow \(id) pid=\(pid)")
            }
        }
        if changed {
            guard isCollapsed else { return }
            if usingNativeAllowList {
                do {
                    let missing = try nativeAllowList.apply(hidden: hiddenBundleIDs)
                    btlog("native menu bar launch sync pending=\(missing.sorted())")
                } catch {
                    btlog("native menu bar launch sync failed: \(error.localizedDescription)")
                }
                return
            }
            // 新 App 的状态项只在“未限制”状态下才会真正画出来。先把断言撤掉，
            // 给它一个短暂窗口创建状态项，再把新 bundle id 并入白名单重建断言；
            // 单靠更新 allowed 列表，系统不会补画已经创建失败的那一枚。
            expandWithoutNotify()
            isCollapsed = false
            stopLaunchWatch()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingAllowRebuild = nil
                self.rebuildAssertion()
                self.startLaunchWatch()
            }
            pendingAllowRebuild = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        }
    }

    // MARK: - 收起 / 展开

    /// 收起：hidden 里的 App 不再画图标，hiddenSystem 里的系统项也不再画
    @discardableResult
    func collapse(hiding hidden: Set<String>, systemItems hiddenSystem: Set<Int> = []) -> Bool {
        btlog("hider collapse requested apps=\(hidden.count) system=\(hiddenSystem.sorted()) native=\(nativeAllowList.isAvailable)")
        guard isAvailable else { return false }
        // 只有固定系统项隐藏才需要旧的评估模式；普通 App 使用原生允许开关，
        // 日期点击不再撤销任何断言，也不安装点击桥接。
        let needsAssessment = hiddenSystem.contains { $0 < 100 }
        if needsAssessment, !assessmentAvailable { return false }
        if !needsAssessment, nativeAllowList.isAvailable {
            do {
                let missing = try nativeAllowList.apply(hidden: hidden)
                btlog("native menu bar preference write completed pending=\(missing.sorted())")
                pendingAllowRebuild?.cancel()
                pendingAllowRebuild = nil
                stopLaunchWatch()
                expandWithoutNotify()
                clockInteractionSuspended = false
                clockClickBridge?.stop()
                clockClickBridge = nil
                hiddenBundleIDs = hidden
                hiddenSystemItems = hiddenSystem
                usingNativeAllowList = true
                nativeHiddenBundleIDs = hidden.subtracting(missing)
                isCollapsed = true
                appliedApps = nativeHiddenBundleIDs
                appliedSystemItems = hiddenSystem
                hasEverActivated = true
                btlog("native menu bar applied hidden=\(hidden.count) pending=\(missing.sorted())")
                onStateChange?()
                return true
            } catch {
                // 原生偏好写入失败不悄悄降级到会闪动的评估模式。
                btlog("native menu bar apply failed: \(error.localizedDescription)")
                return false
            }
        }
        if usingNativeAllowList {
            // 先让评估模式接管，再恢复原生开关，避免模式切换时图标短暂出现。
            usingNativeAllowList = false
            isCollapsed = false
            nativeHiddenBundleIDs = []
            restoreNativeAllowListAfterAssertion = true
        }
        // 集合没变就别重建断言：每次 rebuild 都要先撤旧断言，撤的一瞬间所有已隐藏图标
        // 会重新画出来再消失（整条菜单栏闪一下）。扫描后的对齐、重复点同一项都会走到这里
        if isCollapsed, hidden == hiddenBundleIDs, hiddenSystem == hiddenSystemItems {
            startLaunchWatch()
            return true
        }
        hiddenBundleIDs = hidden
        hiddenSystemItems = hiddenSystem
        pendingAllowRebuild?.cancel()
        pendingAllowRebuild = nil
        startLaunchWatch()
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
        pendingAllowRebuild?.cancel()
        pendingAllowRebuild = nil
        stopLaunchWatch()
        if let assertion {
            sendV0(assertion, NSSelectorFromString("invalidate"))
        }
        assertion = nil
        assertionGeneration += 1
        isCollapsed = false
        clockInteractionSuspended = false
        clockClickBridge?.stop()
        clockClickBridge = nil
        nativeAllowList.restoreOwnedChanges()
        usingNativeAllowList = false
        restoreNativeAllowListAfterAssertion = false
        nativeHiddenBundleIDs = []
        onStateChange?()
    }

    // MARK: - 断言

    private func rebuildAssertion() {
        if usingNativeAllowList {
            do {
                let missing = try nativeAllowList.apply(hidden: hiddenBundleIDs)
                nativeHiddenBundleIDs = hiddenBundleIDs.subtracting(missing)
                appliedApps = nativeHiddenBundleIDs
            }
            catch { btlog("native menu bar refresh failed: \(error.localizedDescription)") }
            return
        }
        // 日期点击恢复期间只更新目标名单，等系统处理点击后再建新断言。
        guard !clockInteractionSuspended else { return }
        expandWithoutNotify()
        isCollapsed = false
        guard let config = makeConfiguration() else { return }
        guard let cls = assertionClass else { return }
        let alloced = send0(cls, NSSelectorFromString("alloc"))
        let fresh = send1(alloced, NSSelectorFromString("init"), config)
        assertion = fresh
        isCollapsed = true
        let generation = assertionGeneration
        let targetApps = hiddenBundleIDs
        let targetSystemItems = hiddenSystemItems
        btlog("hider assertion activation requested generation=\(generation)")

        let handler: @convention(block) (AnyObject?) -> Void = { [weak self] error in
            guard let self else { return }
            btlog("hider assertion activation callback generation=\(generation) error=\(error.map { String(describing: $0) } ?? "nil")")
            DispatchQueue.main.async {
                guard self.assertionGeneration == generation, self.isCollapsed else { return }
                if error == nil {
                    self.appliedApps = targetApps
                    self.appliedSystemItems = targetSystemItems
                    self.hasEverActivated = true
                    if self.restoreNativeAllowListAfterAssertion {
                        self.restoreNativeAllowListAfterAssertion = false
                        self.nativeAllowList.restoreOwnedChanges()
                    }
                    self.updateClockClickBridge()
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
        assertionGeneration += 1
        if let assertion {
            sendV0(assertion, NSSelectorFromString("invalidate"))
        }
        assertion = nil
    }

    private func updateClockClickBridge() {
        guard !usingNativeAllowList else {
            clockClickBridge?.stop()
            clockClickBridge = nil
            return
        }
        guard !hiddenSystemItems.contains(2) else {
            clockClickBridge?.stop()
            clockClickBridge = nil
            return
        }
        guard clockClickBridge == nil else { return }
        let bridge = NotificationCenterClickBridge(suspend: { [weak self] in
            guard let self, self.isCollapsed else { return }
            self.clockInteractionSuspended = true
            self.expandWithoutNotify()
            btlog("hider clock click: temporarily released restriction")
        }, resume: { [weak self] in
            guard let self, self.isCollapsed, self.clockInteractionSuspended else { return }
            self.clockInteractionSuspended = false
            self.rebuildAssertion()
            btlog("hider clock click: restored restriction")
        })
        if bridge.start() {
            clockClickBridge = bridge
            btlog("hider clock click: event tap enabled")
        } else {
            btlog("hider clock click: event tap unavailable (existing accessibility permission required)")
        }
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
        allowed.formUnion(launchedBundleIDs)
        allowed.formUnion(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        allowed.subtract(hiddenBundleIDs)
        if let own = Bundle.main.bundleIdentifier { allowed.insert(own) }

        let bundles: [NSString] = allowed.sorted().map { $0 as NSString }
        btlog("hider config allowed=\(allowed.count) hidden=\(hiddenBundleIDs.count) hasTest3=\(allowed.contains("com.test.menubar3"))")

        let alloced = send0(cls, NSSelectorFromString("alloc"))
        return send2(alloced,
                     NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:"),
                     systemItems as NSArray, bundles as NSArray)
    }
}
