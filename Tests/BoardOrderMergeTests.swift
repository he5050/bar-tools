import Foundation

@main
struct BoardOrderMergeTests {
    static func main() {
        // 过滤态只有两项：拖完不能把其余 21 项吞掉
        let full = (0..<23).map { "app:item\($0)" }
        let filtered = [full[2], full[9]]
        let swapped = [filtered[1], filtered[0]]
        let merged = BoardOrderMerge.merging(full, reordered: swapped)
        precondition(merged.count == full.count, "count changed: \(merged.count)")
        precondition(Set(merged) == Set(full), "lost items")
        precondition(merged[2] == full[9] && merged[9] == full[2], "subset not reordered")
        precondition(merged.filter { $0 == full[2] }.count == 1, "duplicate")

        // 空重排 = 原样返回
        precondition(BoardOrderMerge.merging(full, reordered: []) == full)
        // 完整两段（未过滤）与旧行为一致
        precondition(BoardOrderMerge.merging(full, reordered: full.reversed()) == full.reversed())
        // 子集里有、完整列表没有的 id 也不能丢
        let extra = BoardOrderMerge.merging(["a", "b"], reordered: ["b", "z"])
        precondition(extra == ["a", "b", "z"], "leftover dropped: \(extra)")
        print("PASS: board order merge keeps unfiltered items and reorders only the dragged subset")
    }
}
