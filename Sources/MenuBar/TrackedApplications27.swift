import Foundation

/// The binary property-list shape used by MenuBarAgent's trackedApplications preference.
enum TrackedApplications27 {
    static func entries(in array: [Any]) -> [(bundleID: String, valueIndex: Int, allowed: Bool)] {
        guard array.count >= 2 else { return [] }
        var result: [(String, Int, Bool)] = []
        for keyIndex in stride(from: 0, to: array.count - 1, by: 2) {
            guard
                let key = array[keyIndex] as? [String: Any], key.count == 1,
                let bundle = key["bundle"] as? [String: Any],
                let bundleID = bundle["_0"] as? String,
                let value = array[keyIndex + 1] as? [String: Any],
                let allowed = value["isAllowed"] as? Bool
            else { continue }
            result.append((bundleID, keyIndex + 1, allowed))
        }
        return result
    }

    static func allowedStates(in array: [Any]) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for entry in entries(in: array) {
            result[entry.bundleID] = (result[entry.bundleID] ?? false) || entry.allowed
        }
        return result
    }

    static func settingAllowed(_ allowed: Bool, for bundleIDs: Set<String>, in array: [Any])
        -> (array: [Any], changed: Set<String>) {
        guard !bundleIDs.isEmpty else { return (array, []) }
        var result = array
        var changed = Set<String>()
        for entry in entries(in: array) where bundleIDs.contains(entry.bundleID) && entry.allowed != allowed {
            guard var value = array[entry.valueIndex] as? [String: Any] else { continue }
            value["isAllowed"] = allowed
            result[entry.valueIndex] = value
            changed.insert(entry.bundleID)
        }
        return (result, changed)
    }

    /// MenuBarAgent can retain an old adhoc location when an app is rebuilt or moved.
    /// Keep existing locations, but ensure the bundle location is present so the
    /// allow-list entry applies to the currently registered menu item.
    static func ensureBundleLocations(for bundleIDs: Set<String>, in array: [Any])
        -> (array: [Any], changed: Set<String>) {
        guard !bundleIDs.isEmpty else { return (array, []) }
        var result = array
        var changed = Set<String>()
        for entry in entries(in: array) where bundleIDs.contains(entry.bundleID) {
            guard var value = array[entry.valueIndex] as? [String: Any] else { continue }
            var locations = value["menuItemLocations"] as? [[String: Any]] ?? []
            let hasBundleLocation = locations.contains {
                (($0["bundle"] as? [String: Any])?["_0"] as? String) == entry.bundleID
            }
            guard !hasBundleLocation else { continue }
            locations.append(["bundle": ["_0": entry.bundleID]])
            value["menuItemLocations"] = locations
            result[entry.valueIndex] = value
            changed.insert(entry.bundleID)
        }
        return (result, changed)
    }

    static func decode(_ data: Data) -> [Any]? {
        try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any]
    }

    static func encode(_ array: [Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: array, format: .binary, options: 0)
    }
}
