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
        let document = try JSONDecoder().decode(BackupDocument.self, from: data)
        guard document.version == 1, (0.3...2.0).contains(document.preferences.hoverDelay) else {
            throw BackupError.invalidFormat
        }
        return document
    }
}

enum BackupError: Error {
    case invalidFormat
}
