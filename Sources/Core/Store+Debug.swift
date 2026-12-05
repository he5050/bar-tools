import Foundation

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
