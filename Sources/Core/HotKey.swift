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

private func hotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return OSStatus(eventNotHandledErr) }
    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    btlog("hotkey fired")
    DispatchQueue.main.async { manager.fire() }
    return noErr
}

final class HotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var action: (() -> Void)?

    fileprivate func fire() {
        action?()
    }

    /// 注册热键。返回 RegisterEventHotKey 的状态码：
    /// `noErr` 成功；`eventHotKeyExistsErr` 表示已被其他进程（或本应用另一组）占用。
    @discardableResult
    func register(_ binding: KeyBinding, action: @escaping () -> Void) -> OSStatus {
        unregister()
        self.action = action

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            hotKeyCallback,
            1,
            &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x42544944), id: 1)
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        btlog("register key=\(binding.keyCode) mod=\(binding.modifiers) status=\(status)")
        return status
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    deinit { unregister() }
}
