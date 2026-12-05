import AppKit
import Carbon.HIToolbox

/// 快捷键组合键的字符串化辅助
enum ShortcutString {
    /// ANSI 主键位 keyCode → 显示字符
    private static let keyChars: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 32: "U", 34: "I", 31: "O", 35: "P", 37: "L",
        38: "J", 40: "K", 45: "N", 46: "M",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "5", 23: "6", 26: "7",
        28: "8", 25: "9", 29: "0"
    ]

    static func character(keyCode: UInt32) -> String {
        keyChars[keyCode] ?? "⌨\(keyCode)"
    }

    static func modifiers(_ modifiers: UInt32) -> String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        return s
    }

    static func string(_ binding: KeyBinding) -> String {
        modifiers(binding.modifiers) + character(keyCode: binding.keyCode)
    }
}

/// 录制一组快捷键的按钮视图：点击后按下目标组合键即捕获
final class KeyRecorder: NSControl {
    /// 捕获到新绑定后回调
    var onChange: ((KeyBinding) -> Void)?
    /// 录到了不安全的组合（没有 ⌃ 或 ⌥）：交回上层提示，不提交
    var onInvalid: ((String) -> Void)?

    private var binding: KeyBinding
    private var recording = false
    /// 录制过程中暂存的修饰键（提交前不写回 binding）
    private var pendingModifiers: UInt32 = 0

    private let titleLabel = NSTextField(labelWithString: "")

    init(binding: KeyBinding) {
        self.binding = binding
        super.init(frame: .zero)
        setup()
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = Theme.cellRadius
        layer?.borderWidth = 1
        layer?.borderColor = Theme.tertiary.cgColor
        addSubview(titleLabel)
        titleLabel.font = Theme.font(12)
        titleLabel.textColor = Theme.secondary
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        frame = NSRect(x: 0, y: 0, width: 104, height: 28)
        widthAnchor.constraint(equalToConstant: 104).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    func setBinding(_ binding: KeyBinding) {
        self.binding = binding
        pendingModifiers = binding.modifiers
        render()
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        recording = true
        pendingModifiers = binding.modifiers
        render()
    }

    override func flagsChanged(with event: NSEvent) {
        guard recording else { return }
        pendingModifiers = KeyBinding.carbonModifiers(from: event.modifierFlags)
        render()
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return }
        // 纯修饰键（⌃⌥⇧⌘）不提交，等主按键
        guard let chars = event.charactersIgnoringModifiers,
              !chars.isEmpty,
              chars.first?.isLetter == true || chars.first?.isNumber == true else { return }
        let mods = KeyBinding.carbonModifiers(from: event.modifierFlags)
        // 必须带 ⌃ 或 ⌥：只带 ⌘ 的 ⌘C、⌘Q、⌘W 同样会被全局抢占，
        // 让所有 App 的复制、退出、关窗失效；单独的字母键更不能注册。
        let safeModifiers = UInt32(controlKey) | UInt32(optionKey)
        guard mods & safeModifiers != 0 else {
            onInvalid?("快捷键需要带上 ⌃ 或 ⌥，避免占用 ⌘C / ⌘Q 等系统组合")
            return
        }
        let binding = KeyBinding(keyCode: UInt32(event.keyCode), modifiers: mods)
        recording = false
        self.binding = binding
        onChange?(binding)
        render()
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        render()
        return true
    }

    private func render() {
        if recording {
            let mods = ShortcutString.modifiers(pendingModifiers)
            titleLabel.stringValue = mods.isEmpty ? "按组合键…" : mods + "…"
            layer?.backgroundColor = Theme.hoverFill.cgColor
        } else {
            titleLabel.stringValue = ShortcutString.string(binding)
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
