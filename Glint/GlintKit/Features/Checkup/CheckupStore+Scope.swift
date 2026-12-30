import Foundation
import GlintCore

// Which Cleanup categories the 점검 stages count and run, and how far the 잡동사니 stage's ring segment has come.

extension CheckupStore {
    /// Cleanup categories no 점검 area counts or runs: Time Machine snapshots belong to the performance area (its own
    /// snapshot path), so the same snapshot is never counted or deleted twice. 정리 still offers them on its own screen.
    public static let excludedCleanupCategories: Set<String> = [GlintJunkCatalog.localSnapshotsID]

    static func isExcluded(_ category: String) -> Bool { excludedCleanupCategories.contains(category) }

    /// A Cleanup row some 점검 stage shows (its group belongs to an area and the category is not excluded).
    func isStaged(_ row: CleanupStore.CategoryRow) -> Bool {
        Area.containing(group: row.group) != nil && !Self.isExcluded(row.id)
    }

    /// The 잡동사니 stage's progress, 0...1: the walk, the duplicate check, then the picture comparison, which moves with
    /// the images fingerprinted so far (it can be the longest stage).
    private static let comparingStart = 0.92
    private static let clutterDone = 0.97

    static func clutterProgress(_ progress: ClutterProgress?, previous: Int = 0) -> Double {
        guard let p = progress else { return 0.04 }
        switch p.phase {
        case .walking:
            let ratio = previous > 0 ? Double(p.filesSeen) / Double(previous) :
                log1p(Double(p.filesSeen)) / log1p(1_000_000)
            return 0.08 + 0.60 * min(1, ratio)
        case .hashing:
            switch p.duplicatePass {
            case .samples(let count, let total): return 0.72 + 0.08 * min(1, Double(count) / Double(max(total, 1)))
            case .full(let count, let total): return min(comparingStart, 0.8 + 0.12 * Double(count) / Double(max(total, 1)))
            case nil: return 0.72
            }
        case .comparingImages:
            let fraction = min(1, Double(p.imagesCompared) / Double(max(p.imageCandidates, 1)))
            return min(clutterDone, comparingStart + (clutterDone - comparingStart) * fraction)
        case .done: return clutterDone
        }
    }
}
