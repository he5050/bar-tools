import Foundation

struct IgnoredAppChoice: Identifiable, Equatable {
    let bundleID: String
    let title: String

    var id: String { bundleID }

    static func make(bundleIDs: [String], displayNames: [String: String]) -> [IgnoredAppChoice] {
        let sortedIDs = Array(Set(bundleIDs)).sorted()
        let idsByName = Dictionary(grouping: sortedIDs) { displayNames[$0] ?? $0 }

        return sortedIDs.map { bundleID in
            let name = displayNames[bundleID] ?? bundleID
            let title = (idsByName[name]?.count ?? 0) > 1 ? "\(name) (\(bundleID))" : name
            return IgnoredAppChoice(bundleID: bundleID, title: title)
        }
    }
}
