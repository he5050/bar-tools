import AppKit
import ApplicationServices

/// 在日期点击期间为系统的通知中心动作暂时让出菜单栏限制。
final class NotificationCenterClickBridge {
    typealias Schedule = (TimeInterval, @escaping () -> Void) -> DispatchWorkItem

    private let injectedFrames: (() -> [CGRect])?
    private let suspend: () -> Void
    private let resume: () -> Void
    private let post: (CGEvent) -> Void
    private let schedule: Schedule
    private static let replayMarker: Int64 = 0x4254434C4F434B
    private var down: CGEvent?
    private var up: CGEvent?
    private var recovering = false
    private var collapseCancelled = false
    private var work: DispatchWorkItem?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    init(clockFrames: (() -> [CGRect])? = nil, suspend: @escaping () -> Void,
         resume: @escaping () -> Void,
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) },
         schedule: @escaping Schedule = { delay, block in
             let item = DispatchWorkItem(block: block)
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
             return item
         }) {
        injectedFrames = clockFrames
        self.suspend = suspend
        self.resume = resume
        self.post = post
        self.schedule = schedule
    }

    /// 沿用已有辅助功能权限；不调用任何带授权提示的 API。
    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.leftMouseUp.rawValue)
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let bridge = Unmanaged<NotificationCenterClickBridge>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    // 先清理被扣住的按键，避免禁用后丢失 mouseUp。
                    bridge.flushClick()
                    bridge.recovering = false
                    bridge.work?.cancel()
                    bridge.work = nil
                    bridge.resume()
                    if let tap = bridge.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                return bridge.consume(type, event: event) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0) else { return false }
        tap = newTap
        source = newSource
        CFRunLoopAddSource(CFRunLoopGetMain(), newSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        return true
    }

    /// 只扣住日期的普通左击；修饰键点击（例如 Option 点时间）仍交给系统。
    func consume(_ type: CGEventType, event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != Self.replayMarker else { return false }
        if type == .leftMouseDown {
            let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
            guard !recovering, event.flags.intersection(modifiers).isEmpty,
                  isClockLocation(event.location),
                  let copy = event.copy() else { return false }
            down = copy
            recovering = true
            collapseCancelled = false
            suspend()
            return true
        }
        guard type == .leftMouseUp, down != nil, up == nil else { return false }
        guard isClockLocation(event.location), let copy = event.copy() else {
            // 用户按下后拖走：取消这次点击，不打开通知中心。
            down = nil
            recovering = false
            resume()
            return true
        }
        up = copy
        // 通知中心通过异步 XPC 收到限制变化，不能撤销后立刻重放。
        work = schedule(0.25) { [weak self] in
            guard let self else { return }
            self.flushClick()
            self.work = self.schedule(0.25) { [weak self] in
                guard let self else { return }
                self.work = nil
                self.recovering = false
                if !self.collapseCancelled { self.resume() }
            }
        }
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        work?.cancel()
        work = nil
        // 手动展开时不能再自动收起，但已吞掉的原始点击仍要送达。
        collapseCancelled = true
        flushClick()
        recovering = false
    }

    private func flushClick() {
        for event in [down, up].compactMap({ $0 }) {
            event.setIntegerValueField(.eventSourceUserData, value: Self.replayMarker)
            post(event)
        }
        down = nil
        up = nil
    }

    private func isClockLocation(_ point: CGPoint) -> Bool {
        if let injectedFrames { return injectedFrames().contains { $0.contains(point) } }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return false }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(hit, kAXIdentifierAttribute as CFString, &raw) == .success else {
            return false
        }
        return raw as? String == "com.apple.menuextra.clock"
    }

    deinit { stop() }
}
