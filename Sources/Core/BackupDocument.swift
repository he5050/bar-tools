import Foundation

struct BackupDocument: Decodable {
    struct Hidden: Decodable {
        let apps: [String]
        let systemItems: [Int]
        let ignored: [String]?
    }

    struct ShelfItem: Codable, Equatable {
        let path: String
        let name: String
    }

    struct KeyBinding: Decodable {
        let keyCode: UInt32
        let modifiers: UInt32
    }

    struct Preferences: Decodable {
        let hoverOpen: Bool
        let hoverDelay: Double
        let closeOnResign: Bool
        let rememberPanelFrame: Bool
        let searchEnabled: Bool
        let boardOrder: [String]
        let openPanelKey: KeyBinding
        let toggleMenuBarKey: KeyBinding
    }

    let version: Int
    let hidden: Hidden
    let shelf: [ShelfItem]
    let preferences: Preferences

    static func decode(_ data: Data) throws -> BackupDocument {
        // 备份来自用户选择的本地文件：先限大小，避免超大 JSON 在主线程解码时卡死/爆内存
        guard data.count <= 2_000_000 else { throw BackupError.tooLarge }
        let document = try JSONDecoder().decode(BackupDocument.self, from: data)
        guard document.version == 1, (0.3...2.0).contains(document.preferences.hoverDelay) else {
            throw BackupError.invalidFormat
        }
        guard document.hidden.apps.count <= 5_000,
              document.hidden.systemItems.count <= 256,
              (document.hidden.ignored?.count ?? 0) <= 5_000,
              document.shelf.count <= 500,
              document.preferences.boardOrder.count <= 5_000 else {
            throw BackupError.tooManyItems
        }
        return document
    }
}

enum BackupError: Error {
    case invalidFormat
    case tooLarge
    case tooManyItems
    case unsafeHotkey
}
