import Foundation

/// 面板顺序合并：拖动只发生在一段（甚至只是过滤后的子集）里，
/// 落盘时必须保留没参与拖动的项，否则过滤态拖一下就会把整份顺序删剩两条。
enum BoardOrderMerge {
    static func merging(_ full: [String], reordered: [String]) -> [String] {
        guard !reordered.isEmpty else { return full }
        let moving = Set(reordered)
        var pending = reordered.makeIterator()
        var result: [String] = []
        result.reserveCapacity(max(full.count, reordered.count))
        for id in full {
            if moving.contains(id) {
                if let next = pending.next() { result.append(next) }
            } else {
                result.append(id)
            }
        }
        while let next = pending.next() { result.append(next) }
        return result
    }
}
