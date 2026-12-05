import AppKit

extension Store {
    /// 用户点“授予辅助功能”时才弹系统授权；这里只做一次主动请求
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        axTrusted = AXIsProcessTrustedWithOptions(options)
    }
}
