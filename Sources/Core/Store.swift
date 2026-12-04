import AppKit
import Combine

struct ShelfEntry: Identifiable, Codable, Hashable {
    var path: String
    var name: String
    var id: String { path }
}

struct AppInfo: Identifiable, Hashable {
    let path: String
    let name: String
    let bundleID: String
    let searchKey: String
    var id: String { path }
}

struct MenuBarItemInfo: Identifiable, Hashable {
    let id: String
    let pid: Int32
    let appName: String
    let title: String
    let frame: CGRect
}

final class Store: ObservableObject {
    static let shared = Store()

    @Published var shelf: [ShelfEntry] = []
    @Published var catalog: [AppInfo] = []
    @Published var menuBarItems: [MenuBarItemInfo] = []
    /// 有菜单栏图标、但 AX 枚举不到的 App（靠偏好域里的状态项痕迹探测出来）
    @Published var noAXMenuBarApps: Set<String> = []
    @Published var axTrusted: Bool = AXIsProcessTrusted()
    @Published var isCatalogLoading = false
    @Published var toast: String = ""
    /// 被收进面板的 App（按 bundle id，整体隐藏其菜单栏图标）
    @Published var hiddenApps: Set<String> = []
    /// 被用户忽略、不再列进面板的 App（按 bundle id 持久化）
    @Published var ignoredApps: Set<String> = []
    /// 被收进面板的系统项（allowedSystemItems 索引）
    @Published var hiddenSystemItems: Set<Int> = []
    /// 菜单栏是否处于"收起"状态
    @Published var menuBarCollapsed = false
    /// 分区板里的自定义顺序（"app:bundleID" / "sys:index"），拖动排序后持久化。
    /// 读的时候就去重：偏好域可能被手改或从别处同步过来，带重复 id 会让排序逻辑出错
    @Published var boardOrder: [String] = {
        let raw = UserDefaults.standard.stringArray(forKey: "boardOrder") ?? []
        var seen = Set<String>()
        return raw.filter { seen.insert($0).inserted }
    }()
    /// 搜索过滤开关，默认关闭：不给搜索框留常驻空间，面板优先紧凑
    @Published var searchEnabled: Bool = UserDefaults.standard.object(forKey: "searchEnabled") as? Bool ?? false {
        didSet { UserDefaults.standard.set(searchEnabled, forKey: "searchEnabled") }
    }

    /// 记住分区板顺序：先上区 id，再下区 id
    func saveBoardOrder(_ ids: [String]) {
        boardOrder = ids
        UserDefaults.standard.set(ids, forKey: "boardOrder")
    }

    var hiderAvailable: Bool { MenuBarHider.shared.isAvailable }
    /// 鼠标悬停状态栏图标是否自动展开
    var hoverOpen: Bool {
        get { UserDefaults.standard.object(forKey: "hoverOpen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "hoverOpen") }
    }
    /// 悬停多少秒后自动展开（0.3–2.0）
    var hoverDelay: TimeInterval {
        get { UserDefaults.standard.object(forKey: "hoverDelay") as? Double ?? 0.6 }
        set { UserDefaults.standard.set(newValue, forKey: "hoverDelay") }
    }
    /// 面板失去焦点后是否自动关闭
    var closeOnResign: Bool {
        get { UserDefaults.standard.object(forKey: "closeOnResign") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "closeOnResign") }
    }
    /// 是否记忆面板上次位置
    var rememberPanelFrame: Bool {
        get { UserDefaults.standard.object(forKey: "rememberPanelFrame") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "rememberPanelFrame") }
    }
    /// 是否已完成首启引导（关闭引导卡，或已收起过任意 App）
    var hasOnboarded: Bool {
        get { UserDefaults.standard.bool(forKey: "onboarded") }
        set { UserDefaults.standard.set(newValue, forKey: "onboarded") }
    }
    func markOnboarded() { hasOnboarded = true }

    // MARK: - 快捷键绑定

    /// 打开面板快捷键（默认 ⌃⌥B）
    var openPanelBinding: KeyBinding {
        get { Self.loadBinding("openPanelKey", fallback: .default) }
        set { Self.saveBinding("openPanelKey", newValue) }
    }
    /// 收起 / 展开菜单栏快捷键（默认 ⌃⌥H）
    var toggleMenuBarBinding: KeyBinding {
        get { Self.loadBinding("toggleMenuBarKey", fallback: .defaultToggle) }
        set { Self.saveBinding("toggleMenuBarKey", newValue) }
    }

    private static func loadBinding(_ key: String, fallback: KeyBinding) -> KeyBinding {
        guard let dict = UserDefaults.standard.dictionary(forKey: key),
              let code = dict["keyCode"] as? Int,
              let mod = dict["modifiers"] as? Int else { return fallback }
        return KeyBinding(keyCode: UInt32(code), modifiers: UInt32(mod))
    }

    private static func saveBinding(_ key: String, _ binding: KeyBinding) {
        UserDefaults.standard.set([
            "keyCode": Int(binding.keyCode),
            "modifiers": Int(binding.modifiers)
        ], forKey: key)
    }

    // MARK: - 开机自启（LaunchAgent）

    private var agentPlistURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LaunchAgents")
            .appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "com.tools.bartools").plist")
    }

    /// 开机是否自动启动（以 LaunchAgent plist 是否存在为准）
    var launchAtLogin: Bool {
        get { FileManager.default.fileExists(atPath: agentPlistURL.path) }
        set { newValue ? enableLaunchAtLogin() : disableLaunchAtLogin() }
    }

    private func enableLaunchAtLogin() {
        // 用当前进程的真实路径：写死 /Applications 的话，从 build/ 或 ~/Applications 启动时
        // 勾上"开机自启"，重启后 launchd 找不到可执行文件
        let appPath = Bundle.main.executableURL?.path
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/BarTools").path
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(Bundle.main.bundleIdentifier ?? "com.tools.bartools")</string>
            <key>ProgramArguments</key>
            <array><string>\(appPath)</string><string>--agent</string></array>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key>
            <dict><key>SuccessfulExit</key><false/></dict>
            <key>ProcessType</key><string>Interactive</string>
        </dict>
        </plist>
        """
        try? FileManager.default.createDirectory(
            at: agentPlistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? plist.write(to: agentPlistURL, atomically: true, encoding: .utf8)
        launchctl("bootstrap", "gui/\(getuid())", agentPlistURL.path)
    }

    private func disableLaunchAtLogin() {
        launchctl("bootout", "gui/\(getuid())/\(Bundle.main.bundleIdentifier ?? "com.tools.bartools")")
        try? FileManager.default.removeItem(at: agentPlistURL)
    }

    private func launchctl(_ args: String...) {
        let p = Process()
        p.launchPath = "/bin/launchctl"
        p.arguments = args
        try? p.run()
    }

    private var toastWorkItem: DispatchWorkItem?
    private var lastCatalogRefresh = Date.distantPast
    private var lastMenuBarScan = Date.distantPast
    /// 扫描进行中：避免定时刷新和用户操作并发扫描
    private var menuBarScanInFlight = false
    /// App 启停触发的补扫合并用：短时间内多次启停只扫一次
    private var scanSoonWork: DispatchWorkItem?
    /// 扫描进行中又收到扫描请求：本轮结束后立刻补一轮
    private var scanAgainAfterCurrent = false

    init() {
        // 菜单栏图标的增减几乎都来自 App 启停。NSWorkspace 的启停通知在 macOS 上
        // 并不可靠（实测收不到），所以自己盯"运行中的 App 集合"：一秒半比一次，
        // 集合变了就补扫，比等面板 2.5s 轮询更跟手，开销只是枚举进程列表
        startAppLifeWatch()
    }

    /// 合并短时间内的多次扫描请求后补扫一次
    func scanMenuBarSoon(after delay: TimeInterval = 0.5) {
        scanSoonWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scanMenuBar() }
        scanSoonWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 按几个时间点各补扫一次（不取消彼此）：App 刚启动时状态项是陆续出现的，
    /// 只扫一次很容易扑空，白等 2.5s 轮询
    private func scanMenuBarLater(_ delays: [TimeInterval]) {
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.scanMenuBar()
            }
        }
    }

    private var appLifeTimer: Timer?
    private var lastRunningApps: Set<String> = []

    private func startAppLifeWatch() {
        lastRunningApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            guard now != self.lastRunningApps else { return }
            let appeared = now.subtracting(self.lastRunningApps)
            let gone = self.lastRunningApps.subtracting(now)
            self.lastRunningApps = now
            btlog("app life +\(appeared.count) -\(gone.count) \(appeared.union(gone).sorted().prefix(3).joined(separator: ","))")
            self.runningAppRevision += 1
            // 顺手刷一次"已安装 App"清单：刚装好的 App 要进白名单，否则它的图标会被系统拒掉
            self.syncHiderSoon()
            // 新起的 App 要过一会儿才把 NSStatusItem 挂到菜单栏上（实测 1~4s 都有），
            // 所以按 0.7/2/4s 补扫几次；退出的用进程判断，扫一次就够
            self.scanMenuBarLater(appeared.isEmpty ? [0.2] : [0.7, 2.0, 4.0])
        }
        RunLoop.main.add(timer, forMode: .common)
        appLifeTimer = timer
    }

    /// 运行中的 App 有增减就自增：上段（已收进面板的图标）要靠它判断哪一格该收起来
    @Published private(set) var runningAppRevision = 0

    private var hiderSyncWork: DispatchWorkItem?

    /// 合并短时间内的多次启停后重算一次隐藏白名单（落启动瞬间常有好几个 helper 一起起）
    private func syncHiderSoon(after delay: TimeInterval = 0.4) {
        hiderSyncWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.hiderSyncWork = nil
            MenuBarHider.shared.syncRunningApps()
        }
        hiderSyncWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 结果真的变了才自增：面板靠它决定要不要回到密集扫描
    private(set) var menuBarRevision = 0
    private let ioQueue = DispatchQueue(label: "bartools.store.io", qos: .userInitiated)

    var storageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BarTools", isDirectory: true)
            .appendingPathComponent("shelf.json")
    }

    var hiddenURL: URL {
        storageURL.deletingLastPathComponent().appendingPathComponent("hidden.json")
    }

    // MARK: - Lifecycle

    func bootstrap() {
        loadShelf()
        loadHidden()
        refreshCatalog()
        refreshAXTrust()
    }

    // MARK: - Shelf

    func loadShelf() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([ShelfEntry].self, from: data) else { return }
        shelf = decoded.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func persist() {
        let entries = shelf
        let url = storageURL
        ioQueue.async {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if let data = try? JSONEncoder().encode(entries) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func addToShelf(_ app: AppInfo) {
        guard !shelf.contains(where: { $0.path == app.path }) else {
            showToast("已在收纳栏中")
            return
        }
        shelf.append(ShelfEntry(path: app.path, name: app.name))
        persist()
        showToast("已加入收纳栏")
    }

    func removeFromShelf(_ entry: ShelfEntry) {
        shelf.removeAll { $0.id == entry.id }
        persist()
    }

    func moveShelf(from offsets: IndexSet, to destination: Int) {
        guard let source = offsets.first, source < shelf.count else { return }
        var array = shelf
        let item = array.remove(at: source)
        var target = destination > source ? destination - 1 : destination
        target = min(max(target, 0), array.count)
        array.insert(item, at: target)
        shelf = array
        persist()
    }

    func isInShelf(_ path: String) -> Bool {
        shelf.contains { $0.path == path }
    }

    // MARK: - 菜单栏收纳（按 App / 按系统项隐藏）

    private struct HiddenState: Codable {
        var apps: [String]
        var systemItems: [Int]
        var ignored: [String]?
    }

    func loadHidden() {
        MenuBarHider.shared.onStateChange = { [weak self] in
            self?.menuBarCollapsed = MenuBarHider.shared.isCollapsed
        }
        // 断言激活失败：菜单栏已回滚到上一次生效的集合，面板数据跟着退回去，别留"隐藏 N 却都在"
        MenuBarHider.shared.onAssertionFailure = { [weak self] in
            guard let self else { return }
            self.hiddenApps = MenuBarHider.shared.appliedApps
            self.hiddenSystemItems = MenuBarHider.shared.appliedSystemItems
            self.persistHidden()
            self.showToast("菜单栏隐藏失败，已还原到上一次生效的状态")
        }
        guard let data = try? Data(contentsOf: hiddenURL) else { return }
        let decoder = JSONDecoder()
        if let state = try? decoder.decode(HiddenState.self, from: data) {
            hiddenApps = Set(state.apps)
            hiddenSystemItems = Set(state.systemItems)
            ignoredApps = Set(state.ignored ?? [])
        } else if let legacy = try? decoder.decode([String].self, from: data) {
            hiddenApps = Set(legacy)
        }
        // 偏好域项（输入法/聚焦）在启动时以系统为真相源：用户在系统设置里动过，
        // 就跟着系统走，不把面板里的旧状态硬写回去
        reconcilePreferenceItems()
        applyHider()
    }

    /// 启动对齐 + 每轮扫描对齐：偏好域项的现状优先，面板状态向系统看齐（只改本地状态，不写偏好）。
    /// 用户在系统设置里改了输入法/聚焦的显示状态，面板要跟；正在下发的写入（pending）期间跳过，
    /// 免得把还没落盘的目标状态又读成旧值、来回改。
    private func reconcilePreferenceItems() {
        var changed = false
        for extra in MenuBarExtras.all {
            guard !MenuBarExtras.hasPending(extra.index) else { continue }
            let actualHidden = MenuBarExtras.isHidden(extra)
            let knownHidden = hiddenSystemItems.contains(extra.index)
            guard actualHidden != knownHidden else { continue }
            if actualHidden { hiddenSystemItems.insert(extra.index) } else { hiddenSystemItems.remove(extra.index) }
            btlog("reconcile \(extra.name) hidden=\(actualHidden)")
            changed = true
        }
        if changed { persistHidden() }
    }

    func persistHidden() {
        let state = HiddenState(apps: Array(hiddenApps).sorted(),
                                systemItems: Array(hiddenSystemItems).sorted(),
                                ignored: Array(ignoredApps).sorted())
        let url = hiddenURL
        ioQueue.async {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if let data = try? JSONEncoder().encode(state) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func isAppHidden(_ bundleID: String) -> Bool {
        hiddenApps.contains(bundleID)
    }

    func isIgnored(_ bundleID: String) -> Bool {
        ignoredApps.contains(bundleID)
    }

    /// 忽略某个 App：从面板移除；若它还在隐藏名单里一并放回，避免留在上区
    func ignoreApp(_ bundleID: String) {
        ignoredApps.insert(bundleID)
        hiddenApps.remove(bundleID)
        persistHidden()
        applyHider()
    }

    /// 取消忽略（预留：设置或右键恢复时用）
    func unignoreApp(_ bundleID: String) {
        ignoredApps.remove(bundleID)
        persistHidden()
    }

    func appPath(for bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
    }

    /// 「已收起的 App」列表：把 hiddenApps 映射成可展示的条目，供主面板图标墙直接铺出来
    func collapsedShelfEntries() -> [ShelfEntry] {
        let own = Bundle.main.bundleIdentifier
        return hiddenApps.sorted().compactMap { bundleID in
            guard bundleID != own,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            else { return nil }
            let bundle = Bundle(path: url.path)
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            return ShelfEntry(path: url.path, name: name)
        }
    }

    func isSystemItemHidden(_ index: Int) -> Bool {
        hiddenSystemItems.contains(index)
    }

    /// 把某个 App 收进面板（或放回菜单栏）。改动即时生效。
    /// 打开 / 激活一个 App（面板里单击图标走这里）
    func activateApp(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            showToast("找不到这个应用")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                self?.showToast("打开失败：\(error.localizedDescription)")
            }
        }
    }

    func setAppHidden(_ bundleID: String, hidden: Bool) {
        guard MenuBarControls.isControllable(bundleID: bundleID) else {
            showToast("当前系统不支持按 App 隐藏")
            return
        }
        if hidden { hiddenApps.insert(bundleID); markOnboarded() } else { hiddenApps.remove(bundleID) }
        persistHidden()
        applyHider()
        let appName = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?
                .deletingPathExtension().lastPathComponent
            ?? "App"
        showToast(hidden ? "\(appName) 已隐藏" : "\(appName) 已显示")
    }

    /// 把某个系统图标收进面板（或放回菜单栏）
    func setSystemItemHidden(_ index: Int, hidden: Bool) {
        guard MenuBarControls.isControllable(systemIndex: index) else {
            showToast("当前系统不支持隐藏系统图标")
            return
        }
        if hidden { hiddenSystemItems.insert(index); markOnboarded() } else { hiddenSystemItems.remove(index) }
        persistHidden()
        applyHider()
        let name = SystemMenuBarCatalog.item(for: index)?.name ?? "系统图标"
        showToast(hidden ? "\(name) 已隐藏" : "\(name) 已显示")
    }

    /// 一键收起：把当前所有可管理的 App 全部收进面板
    func collapseAllApps() {
        guard MenuBarHider.shared.isAvailable else {
            showToast("当前系统不支持按 App 隐藏")
            return
        }
        scanMenuBarIfStale(5)
        let ids = manageableBundleIDs()
        guard !ids.isEmpty else {
            showToast("没找到可收起的图标")
            return
        }
        hiddenApps.formUnion(ids)
        persistHidden()
        applyHider()
        showToast("已收起 \(ids.count) 个图标")
    }

    /// 一键放回：清空收纳名单，图标全部回到菜单栏
    func expandAllApps() {
        hiddenApps.removeAll()
        hiddenSystemItems.removeAll()
        persistHidden()
        applyHider()
        showToast("图标已全部放回菜单栏")
    }

    /// 当前菜单栏上可被"按 App 隐藏"的 bundle id（排除系统图标和自己）
    func manageableBundleIDs() -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let own = Bundle.main.bundleIdentifier
        for item in menuBarItems {
            guard let bundleID = NSRunningApplication(processIdentifier: item.pid)?.bundleIdentifier,
                  bundleID != own, !bundleID.hasPrefix("com.apple."),
                  seen.insert(bundleID).inserted else { continue }
            result.append(bundleID)
        }
        return result
    }

    /// 一键收起 / 一键放回
    func setMenuBarCollapsed(_ collapsed: Bool) {
        guard MenuBarHider.shared.isAvailable else {
            showToast("当前系统不支持按 App 隐藏")
            return
        }
        if collapsed {
            guard !hiddenApps.isEmpty || !hiddenSystemItems.isEmpty else {
                showToast("先把图标收进面板，再来一键收起")
                return
            }
            menuBarCollapsed = MenuBarHider.shared.collapse(hiding: hiddenApps, systemItems: hiddenSystemItems)
            showToast("菜单栏已收起")
        } else {
            MenuBarHider.shared.expand()
            menuBarCollapsed = false
            showToast("菜单栏已展开")
        }
    }

    func toggleMenuBar() {
        setMenuBarCollapsed(!menuBarCollapsed)
    }

    private func applyHider() {
        // 四类图标的唯一写入入口，分支都在 MenuBarControls 里
        menuBarCollapsed = MenuBarControls.apply(hiddenApps: hiddenApps, hiddenSystemItems: hiddenSystemItems)
    }

    // MARK: - Launch

    func launch(path: String) {
        let url = URL(fileURLWithPath: path)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error {
                NSLog("launch failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Catalog

    func refreshCatalogIfNeeded() {
        guard Date().timeIntervalSince(lastCatalogRefresh) > 120 else { return }
        refreshCatalog()
    }

    func refreshCatalog() {
        if isCatalogLoading { return }
        lastCatalogRefresh = Date()
        isCatalogLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let apps = AppCatalog.scan()
            DispatchQueue.main.async {
                self.catalog = apps
                self.isCatalogLoading = false
            }
        }
    }

    func search(_ query: String, limit: Int = 12) -> [AppInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        var scored: [(AppInfo, Int)] = []
        for app in catalog {
            let name = app.name.lowercased()
            let key = app.searchKey
            var score = 0
            if name == q { score = 100 }
            else if name.hasPrefix(q) { score = 80 }
            else if name.contains(q) { score = 60 }
            else if key.contains(q) { score = 40 }
            if score > 0 {
                score += max(0, 10 - app.name.count / 4)
                scored.append((app, score))
            }
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    // MARK: - Menu bar scan

    /// 面板打开 / 定时刷新时用：距上次扫描超过 interval 才真的扫
    func scanMenuBarIfStale(_ interval: TimeInterval = 60) {
        guard Date().timeIntervalSince(lastMenuBarScan) > interval else { return }
        scanMenuBar()
    }

    func scanMenuBar() {
        // 防重入：定时刷新 + 用户操作可能叠在一起，同时扫两遍既浪费又会让列表抖动
        guard !menuBarScanInFlight else { scanAgainAfterCurrent = true; return }
        menuBarScanInFlight = true
        lastMenuBarScan = Date()
        refreshAXTrust()
        // 上一轮的结果要在主线程取，后台扫描拿它做"定向补扫"的对照
        let previous = menuBarItems
        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            var items = StatusItemScanner.scan()
            // 整轮扫描不经意就会漏 1~3 个图标（实测 items 在 11~15 之间跳）。
            // 对"上一轮有、这一轮没扫到、进程还在"的条目先定向重扫一次，
            // 命中就补回来，避免格子闪一下又冒出来
            let scannedPIDs = Set(items.map(\.pid))
            let missingPIDs = Set(previous.map(\.pid))
                .subtracting(scannedPIDs)
                .filter { NSRunningApplication(processIdentifier: $0) != nil }
                .prefix(6)
            if !missingPIDs.isEmpty {
                for pid in missingPIDs {
                    items.append(contentsOf: StatusItemScanner.scan(pid: pid))
                }
                items.sort { $0.frame.minX < $1.frame.minX }
            }
            // 已被 AX 枚举到的 App 直接从"无 AX 图标"候选里排除，避免同一枚图标列两遍
            let axBundleIDs = Set(items.compactMap {
                NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier
            })
            let noAX = StatusItemProbe.isEnabled
                ? StatusItemProbe.bundleIDsWithStatusItemPref(excluding: axBundleIDs)
                : []
            btlog("menuBar scan \(Int(Date().timeIntervalSince(started) * 1000))ms items=\(items.count) noAX=\(noAX.count)")
            DispatchQueue.main.async {
                self.menuBarScanInFlight = false
                // 输入法/聚焦这类走偏好域的项以系统为准：用户在系统设置里改过，面板要跟上
                self.reconcilePreferenceItems()
                // 内容没变就不广播，避免下游无条件重建视图
                let merged = self.mergeWithGrace(items)
                if self.menuBarItems != merged {
                    self.menuBarItems = merged
                    self.menuBarRevision += 1
                }
                let mergedNoAX = self.mergeNoAXWithGrace(noAX)
                if self.noAXMenuBarApps != mergedNoAX { self.noAXMenuBarApps = mergedNoAX }
            }
            // 扫描期间又有人要扫：这一轮扫完马上补一轮，别把请求丢掉
            DispatchQueue.main.async {
                guard self.scanAgainAfterCurrent else { return }
                self.scanAgainAfterCurrent = false
                self.scanMenuBar()
            }
        }
    }

    /// 连续几轮扫不到的旧条目按轮淘汰。整轮扫描偶发漏图标已经由 `StatusItemScanner.scan(pid:)`
    /// 定向补过一次，这里只剩「App 还活着但确实撤了图标」的情况，容忍 2 轮就够：
    /// 面板开着约 5s 内消失，不必再等 6 轮（15s）
    private var itemMissTicks: [String: Int] = [:]
    private static let missTolerance = 2

    private func mergeWithGrace(_ scanned: [MenuBarItemInfo]) -> [MenuBarItemInfo] {
        let scannedIDs = Set(scanned.map(\.id))
        var result = scanned
        for old in menuBarItems where !scannedIDs.contains(old.id) {
            // 进程真退了立刻下架，不必等轮数
            guard NSRunningApplication(processIdentifier: old.pid) != nil else {
                itemMissTicks[old.id] = nil
                continue
            }
            let ticks = (itemMissTicks[old.id] ?? 0) + 1
            if ticks <= Self.missTolerance {
                itemMissTicks[old.id] = ticks
                result.append(old)
            } else {
                btlog("drop ghost \(old.appName)/\(old.title)")
                itemMissTicks[old.id] = nil
            }
        }
        for id in scannedIDs { itemMissTicks[id] = nil }
        // 补回来的旧条目要回到它在菜单栏上的位置，否则顺序抖动又会触发一次重绘
        return result.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// 同理：靠偏好域探测出来的「无 AX 图标」候选也会偶发漏检
    private var noAXMissingTicks: [String: Int] = [:]

    private func mergeNoAXWithGrace(_ scanned: Set<String>) -> Set<String> {
        var result = scanned
        for old in noAXMenuBarApps where !scanned.contains(old) {
            let ticks = (noAXMissingTicks[old] ?? 0) + 1
            if ticks <= 2 {
                noAXMissingTicks[old] = ticks
                result.insert(old)
            } else {
                noAXMissingTicks[old] = nil
            }
        }
        for id in scanned { noAXMissingTicks[id] = nil }
        return result
    }

    /// 每次扫描都会问一遍授权状态，但 @Published 赋值即广播——
    /// 无条件赋值会让订阅方（面板）每 2.5s 整板重建一次，肉眼就是"闪一下"
    private func refreshAXTrust() {
        let trusted = AXIsProcessTrusted()
        if axTrusted != trusted { axTrusted = trusted }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        axTrusted = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Toast

    func showToast(_ message: String) {
        toastWorkItem?.cancel()
        toast = message
        let work = DispatchWorkItem { [weak self] in self?.toast = "" }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    // MARK: - 备份 / 恢复

    /// 导出当前全部配置（隐藏名单、忽略名单、收纳栏、偏好、快捷键）为一份 JSON
    func backupData() -> Data? {
        let hidden: [String: Any] = [
            "apps": Array(hiddenApps).sorted(),
            "systemItems": Array(hiddenSystemItems).sorted(),
            "ignored": Array(ignoredApps).sorted()
        ]
        let prefs: [String: Any] = [
            "hoverOpen": hoverOpen,
            "hoverDelay": hoverDelay,
            "closeOnResign": closeOnResign,
            "rememberPanelFrame": rememberPanelFrame,
            "searchEnabled": searchEnabled,
            "boardOrder": boardOrder,
            "openPanelKey": bindingDict(openPanelBinding),
            "toggleMenuBarKey": bindingDict(toggleMenuBarBinding)
        ]
        let shelfJSON: Any = (try? JSONEncoder().encode(shelf))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        let dict: [String: Any] = [
            "version": 1,
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "hidden": hidden,
            "shelf": shelfJSON,
            "preferences": prefs
        ]
        return try? JSONSerialization.data(withJSONObject: dict, options: .prettyPrinted)
    }

    /// 从备份 JSON 恢复配置；格式不符或字段缺失会抛出错误，不改动现有数据
    func restoreBackup(data: Data) throws {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hidden = dict["hidden"] as? [String: Any] else {
            throw BackupError.invalidFormat
        }

        hiddenApps = Set((hidden["apps"] as? [String]) ?? [])
        hiddenSystemItems = Set((hidden["systemItems"] as? [Int]) ?? [])
        ignoredApps = Set((hidden["ignored"] as? [String]) ?? [])

        if let shelfRaw = dict["shelf"],
           let shelfData = try? JSONSerialization.data(withJSONObject: shelfRaw),
           let entries = try? JSONDecoder().decode([ShelfEntry].self, from: shelfData) {
            shelf = entries.filter { FileManager.default.fileExists(atPath: $0.path) }
        }

        if let prefs = dict["preferences"] as? [String: Any] {
            if let v = prefs["hoverOpen"] as? Bool { hoverOpen = v }
            if let v = prefs["hoverDelay"] as? Double { hoverDelay = v }
            if let v = prefs["closeOnResign"] as? Bool { closeOnResign = v }
            if let v = prefs["rememberPanelFrame"] as? Bool { rememberPanelFrame = v }
            if let v = prefs["searchEnabled"] as? Bool { searchEnabled = v }
            if let order = prefs["boardOrder"] as? [String] {
                // 去重：重复 id 会让面板排序时的字典初始化直接崩溃（外部编辑/合并过的备份很容易带重复）
                var seen = Set<String>()
                let clean = order.filter { seen.insert($0).inserted }
                boardOrder = clean
                saveBoardOrder(clean)
            }
            if let b = prefs["openPanelKey"] as? [String: Int] {
                openPanelBinding = KeyBinding(keyCode: UInt32(b["keyCode"] ?? 0), modifiers: UInt32(b["modifiers"] ?? 0))
            }
            if let b = prefs["toggleMenuBarKey"] as? [String: Int] {
                toggleMenuBarBinding = KeyBinding(keyCode: UInt32(b["keyCode"] ?? 0), modifiers: UInt32(b["modifiers"] ?? 0))
            }
        }

        persistHidden()
        persist()
        applyHider()
    }

    private func bindingDict(_ binding: KeyBinding) -> [String: Int] {
        ["keyCode": Int(binding.keyCode), "modifiers": Int(binding.modifiers)]
    }
}

enum BackupError: Error {
    case invalidFormat
}

// MARK: - 调试辅助（仅内存，不落盘）

extension Store {
    func debugPrefillShelf() {
        guard shelf.isEmpty else { return }
        let picks = [
            "/System/Applications/Utilities/Terminal.app",
            "/Applications/Google Chrome.app",
            "/Applications/Visual Studio Code.app",
            "/System/Applications/Notes.app",
            "/System/Applications/Utilities/Activity Monitor.app",
            "/Applications/Alacritty.app"
        ]
        shelf = picks
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { path in
                let name = (Bundle(path: path)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                return ShelfEntry(path: path, name: name)
            }
    }
}
