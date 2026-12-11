import AppKit
import Foundation

@main
struct PanelWindowMovementTests {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let controller = PanelController(store: Store())
        guard let window = controller.window else {
            fatalError("PanelController should create its panel during initialization")
        }
        guard !window.isMovableByWindowBackground else {
            fatalError("Icon drags must not move the panel window")
        }
        print("PASS: icon drags do not move the panel as background")
    }
}
