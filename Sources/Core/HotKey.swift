import AppKit
import Carbon.HIToolbox

/// 一组可持久化的快捷键绑定：Carbon keyCode + Carbon modifiers
struct KeyBinding: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// 默认：⌃⌥B 打开面板
    static let `default` = KeyBinding(
        keyCode: UInt32(kVK_ANSI_B),
        modifiers: UInt32(controlKey | optionKey)
    )
    /// 默认：⌃⌥H 收起 / 展开菜单栏
    static let defaultToggle = KeyBinding(
        keyCode: UInt32(kVK_ANSI_H),
        modifiers: UInt32(controlKey | optionKey)
    )

    /// 全局热键必须带 ⌃ 或 ⌥。只带 ⌘ 的 ⌘C/⌘Q/⌘W 会被 Carbon 当成全局热键抢占，
    /// 让所有 App 的复制、退出、关窗失效；导入备份时也用它做安全闸。
    var isSafeGlobal: Bool {
        modifiers & (UInt32(controlKey) | UInt32(optionKey)) != 0
    }

    /// 把 NSEvent 的修饰键标志换算成 Carbon modifiers
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mod: UInt32 = 0
        if flags.contains(.command) { mod |= UInt32(cmdKey) }
        if flags.contains(.shift) { mod |= UInt32(shiftKey) }
        if flags.contains(.option) { mod |= UInt32(optionKey) }
        if flags.contains(.control) { mod |= UInt32(controlKey) }
        return mod
    }
}

/// 全进程唯一的碳热键分发器。
///
/// 之前每组快捷键各自 `InstallEventHandler`，`EventHotKeyID` 又都写成
/// `(0x42544944, 1)`：同一个应用目标上的多个 handler 只有一个能拿到事件，
/// 结果 ⌃⌥B 实际执行的是后注册的「收起/展开菜单栏」。现在只装一个 handler，
/// 按事件里的 id 分发，每个 manager 拿一个自增 id。
final class HotKeyDispatcher {
    static let shared = HotKeyDispatcher()

    private var handlerRef: EventHandlerRef?
    private var targets: [UInt32: HotKeyManager] = [:]
    private var nextID: UInt32 = 1

    private init() {}

    func allocateID() -> UInt32 {
        defer { nextID += 1 }
        return nextID
    }

    func attach(_ manager: HotKeyManager, id: UInt32) {
        installIfNeeded()
        targets[id] = manager
    }

    func detach(id: UInt32) {
        targets[id] = nil
    }

    fileprivate func dispatch(id: UInt32) {
        targets[id]?.fire()
    }

    private func installIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyHandler,
            1,
            &spec,
            nil,
            &handlerRef
        )
    }
}

/// 只认事件自带的 hot key id，不再"收到任意热键就执行自己"
private func hotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return OSStatus(eventNotHandledErr) }
    btlog("hotkey fired id=\(hotKeyID.id)")
    DispatchQueue.main.async {
        HotKeyDispatcher.shared.dispatch(id: hotKeyID.id)
    }
    return noErr
}

final class HotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var registrationID: UInt32 = 0
    private var action: (() -> Void)?

    fileprivate func fire() {
        action?()
    }

    /// 注册热键。返回 RegisterEventHotKey 的状态码：
    /// `noErr` 成功；`eventHotKeyExistsErr` 表示已被其他进程占用。
    @discardableResult
    func register(_ binding: KeyBinding, action: @escaping () -> Void) -> OSStatus {
        // 最后一道闸：无论调用方是谁，都不允许把 ⌘C / ⌘Q 这类单 ⌘ 组合注册成全局热键
        guard binding.isSafeGlobal else {
            btlog("register rejected unsafe key=\(binding.keyCode) mod=\(binding.modifiers)")
            return OSStatus(paramErr)
        }
        unregister()
        self.action = action

        let id = HotKeyDispatcher.shared.allocateID()
        registrationID = id
        HotKeyDispatcher.shared.attach(self, id: id)

        let hotKeyID = EventHotKeyID(signature: OSType(0x42544944), id: id)
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status != noErr {
            HotKeyDispatcher.shared.detach(id: id)
            hotKeyRef = nil
            registrationID = 0
        }
        btlog("register key=\(binding.keyCode) mod=\(binding.modifiers) id=\(id) status=\(status)")
        return status
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if registrationID != 0 {
            HotKeyDispatcher.shared.detach(id: registrationID)
            registrationID = 0
        }
    }

    deinit { unregister() }
}
