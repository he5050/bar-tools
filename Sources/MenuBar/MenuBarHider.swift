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
        observeWorkspace()
    }

    /// 应用启动/退出时重算白名单，让新启动的 App 也遵守当前设置
    private func observeWorkspace() {
        let center = NotificationCenter.default
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.isCollapsed else { return }
                self.rebuildAssertion()
            }
        }
    }

    // MARK: - 收起 / 展开

    /// 收起：hidden 里的 App 不再画图标，hiddenSystem 里的系统项也不再画
    @discardableResult
    func collapse(hiding hidden: Set<String>, systemItems hiddenSystem: Set<Int> = []) -> Bool {
        guard isAvailable else { return false }
        hiddenBundleIDs = hidden
        hiddenSystemItems = hiddenSystem
        rebuildAssertion()
        onStateChange?()
        return isCollapsed
    }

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
            guard let self, error != nil else { return }
            // 激活失败：撤销并降级，避免系统处于半隐藏状态
            DispatchQueue.main.async {
                self.expand()
                NSLog("BarTools: 隐藏断言激活失败，已降级")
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

    /// 白名单 = 未被隐藏的系统项 + 当前运行且不在隐藏名单里的 App + 自己
    private func makeConfiguration() -> AnyObject? {
        guard let cls = configurationClass else { return nil }
        // 0...255 必须整段放行：只放行「目录里那 5 个」会把蓝牙、屏幕镜像之类一并藏掉。
        // 这里只做一件事——把用户隐藏的索引和 100+ 的保留索引排除在放行名单外。
        let systemItems: [NSNumber] = (0...255)
            .filter { !hiddenSystemItems.contains($0) && !MenuBarExtras.indices.contains($0) }
            .map { NSNumber(value: $0) }

        var bundles: [NSString] = NSWorkspace.shared.runningApplications
            .compactMap { $0.bundleIdentifier }
            .filter { !hiddenBundleIDs.contains($0) }
            .map { $0 as NSString }
        if let own = Bundle.main.bundleIdentifier, !bundles.contains(own as NSString) {
            bundles.append(own as NSString)
        }

        let alloced = send0(cls, NSSelectorFromString("alloc"))
        return send2(alloced,
                     NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:"),
                     systemItems as NSArray, bundles as NSArray)
    }
}
