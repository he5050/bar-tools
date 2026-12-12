import AppKit

@main
struct NotificationCenterClickBridgeTests {
    final class Fixture {
        var effects: [String] = []
        var tasks: [DispatchWorkItem] = []
        lazy var bridge = NotificationCenterClickBridge(
            clockFrames: { [CGRect(x: 1300, y: 0, width: 160, height: 25)] },
            suspend: { self.effects.append("suspend") },
            resume: { self.effects.append("resume") },
            post: { self.effects.append($0.type == .leftMouseDown ? "down" : "up") },
            schedule: { _, block in
                let item = DispatchWorkItem(block: block)
                self.tasks.append(item)
                return item
            })

        func event(_ type: CGEventType, x: CGFloat = 1350, y: CGFloat = 12,
                   flags: CGEventFlags = []) -> CGEvent {
            let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)!
            event.flags = flags
            return event
        }

        func drain() {
            while !tasks.isEmpty { tasks.removeFirst().perform() }
        }
    }

    static func main() {
        let f = Fixture()
        precondition(f.bridge.consume(.leftMouseDown, event: f.event(.leftMouseDown)),
                     "Clock click must be held until the assessment restriction is suspended")
        precondition(f.effects == ["suspend"], "Suspend before delivering either mouse event")
        precondition(f.bridge.consume(.leftMouseUp, event: f.event(.leftMouseUp)))
        f.drain()
        precondition(f.effects == ["suspend", "down", "up", "resume"],
                     "Replay one complete click, then restore the hidden icons")

        let outside = Fixture()
        precondition(!outside.bridge.consume(.leftMouseDown, event: outside.event(.leftMouseDown, x: 1200)))
        precondition(!outside.bridge.consume(.rightMouseDown, event: outside.event(.rightMouseDown)))
        precondition(!outside.bridge.consume(.leftMouseDown, event: outside.event(.leftMouseDown, flags: .maskAlternate)))
        precondition(outside.effects.isEmpty, "Other icons and modified clicks must pass through")

        let cancel = Fixture()
        _ = cancel.bridge.consume(.leftMouseDown, event: cancel.event(.leftMouseDown))
        _ = cancel.bridge.consume(.leftMouseUp, event: cancel.event(.leftMouseUp))
        cancel.bridge.stop()
        cancel.drain()
        precondition(cancel.effects == ["suspend", "down", "up"],
                     "Expanding during recovery must preserve the click and must not collapse again")

        let drag = Fixture()
        _ = drag.bridge.consume(.leftMouseDown, event: drag.event(.leftMouseDown))
        _ = drag.bridge.consume(.leftMouseUp, event: drag.event(.leftMouseUp, y: 90))
        drag.drain()
        precondition(drag.effects == ["suspend", "resume"],
                     "Dragging away from the clock must not open notification center")
        print("PASS: clock click recovery, event boundaries, cancellation and drag release")
    }
}
