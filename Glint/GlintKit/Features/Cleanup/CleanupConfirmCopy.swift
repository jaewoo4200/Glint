import Foundation
import GlintCore

/// The confirmation sheet's words and its one decision (DESIGN.md §10.12, §12.1), as pure functions of the dry-run
/// summary so the store tests read exactly what the sheet shows.
///
/// Two things cannot be undone: emptying a Trash (the 휴지통 group's rows removed for good, the iCloud trash among
/// them) and deleting a Time Machine snapshot (a tool row: no file, no size). Either makes the confirm red and click
/// only and names the step. Snapshot rows are counted apart from the caches removed for good, so the sheet never says
/// "0 B를 바로 지워요" about them.
extension CleanupConfirmSheet {
    static func snapshotCount(_ summary: CleanupStore.PlanSummary) -> Int {
        summary.categories.first { $0.id == GlintJunkCatalog.localSnapshotsID }?.count ?? 0
    }

    /// Broken login items in the plan: tool rows that only unregister an entry (no file, no size, nothing lost).
    static func loginItemCount(_ summary: CleanupStore.PlanSummary) -> Int {
        summary.categories.first { $0.id == GlintJunkCatalog.brokenLoginItemsID }?.count ?? 0
    }

    /// The plan holds nothing but login items to unregister.
    static func unregistersOnly(_ summary: CleanupStore.PlanSummary) -> Bool {
        summary.itemCount > 0 && loginItemCount(summary) == summary.itemCount
    }

    static func emptiesICloudTrash(_ summary: CleanupStore.PlanSummary, trashGroup: Set<String>) -> Bool {
        summary.categories.contains { $0.id == GlintJunkCatalog.icloudTrashID && empties($0, trashGroup: trashGroup) }
    }

    /// The confirm turns red and is not the Return default (Esc still cancels).
    static func isDestructive(_ summary: CleanupStore.PlanSummary, trashGroup: Set<String>) -> Bool {
        guard summary.itemCount > 0 else { return false }
        return summary.permanentCount > loginItemCount(summary) || snapshotCount(summary) > 0 || summary.categories.contains { empties($0, trashGroup: trashGroup) }
    }

    /// The confirm says its result: the step that cannot be undone, else a move or a plain 정리.
    static func confirmTitle(_ summary: CleanupStore.PlanSummary, trashGroup: Set<String>) -> String {
        if summary.itemCount == 0 { return L("닫기", "Close") }
        if unregistersOnly(summary) { return L("등록 해제", "Unregister") }
        if summary.categories.contains(where: { empties($0, trashGroup: trashGroup) }) {
            return L("휴지통 비우고 정리 \(CleanupFormat.bytes(summary.bytes))", "Empty Trash and Clean \(CleanupFormat.bytes(summary.bytes))")
        }
        if snapshotCount(summary) > 0 {
            let files = summary.bytes > 0 ? " \(CleanupFormat.bytes(summary.bytes))" : ""
            return L("스냅샷 삭제하고 정리\(files)", "Delete Snapshots and Clean\(files)")
        }
        if summary.permanentCount == 0 { return L("휴지통으로 옮기기", "Move to Trash") }
        return L("정리 \(CleanupFormat.bytes(summary.bytes))", "Clean \(CleanupFormat.bytes(summary.bytes))")
    }

    /// What happens to what, with the emptied Trashes' amount stated on its own (§12.1: say what cannot be undone and
    /// how much), never folded into what else is removed for good. "앱이 다시 만드는 파일이라" is said only when every
    /// category removed for good is one its owner rebuilds (CleanupCopy.rebuiltByOwner): 깨진 시뮬레이터 and the
    /// like are deleted for good and never come back.
    static func message(_ summary: CleanupStore.PlanSummary, trashGroup: Set<String>) -> String {
        let snapshots = snapshotCount(summary)
        var text = summary.itemCount == 0 ? L("고른 항목이 모두 안전 검사에서 빠졌어요.", "Safety checks excluded the entire selection.") : fileSentences(summary, trashGroup: trashGroup)
        if snapshots > 0 {
            let lead = text.isEmpty ? "" : " "
            text += lead + L("로컬 스냅샷 \(CleanupFormat.count(snapshots))개를 지워요. 지운 스냅샷은 되돌릴 수 없어요.", "Permanently delete \(CleanupFormat.count(snapshots)) local snapshots. This cannot be undone.")
        }
        let loginItems = loginItemCount(summary)
        if loginItems > 0 {
            let lead = text.isEmpty ? "" : " "
            text += lead + L("로그인 항목 \(CleanupFormat.count(loginItems))개는 등록만 해제해요. 파일은 건드리지 않아요.", "Unregister \(CleanupFormat.count(loginItems)) login items. Files will stay in place.")
        }
        if emptiesICloudTrash(summary, trashGroup: trashGroup) { text += " " + CleanupCopy.icloudTrashWarning }
        let skipped = summary.refused.count + summary.needsAdmin.count
        if skipped > 0 { text += L(" \(skipped)개는 건드리지 않아요.", " Leave \(skipped) untouched.") }
        text += unregistersOnly(summary) ? L(" 해제하기 직전에 목록을 한 번 더 확인해요.", " The list will be checked again before removal.")
                                         : L(" 지우기 직전에 한 번 더 확인하고, 실행 중인 앱의 파일은 건너뛰어요.", " Glint rechecks before removal and skips files used by running apps.")
        return text
    }

    /// Tool rows that are not files removed for good: snapshots and login items are worded on their own.
    private static let rowsWordedApart: Set<String> = [GlintJunkCatalog.localSnapshotsID, GlintJunkCatalog.brokenLoginItemsID]

    /// The sentences about files (everything but snapshot and login-item rows); empty when the plan holds only those.
    private static func fileSentences(_ summary: CleanupStore.PlanSummary, trashGroup: Set<String>) -> String {
        let emptiedRows = summary.categories.filter { empties($0, trashGroup: trashGroup) }
        let emptiedCount = emptiedRows.reduce(0) { $0 + $1.count - $1.trashCount }
        let emptiedBytes = emptiedRows.reduce(0) { $0 + $1.bytes - $1.trashBytes }
        let cacheCount = summary.permanentCount - emptiedCount - snapshotCount(summary) - loginItemCount(summary)
        let cacheBytes = summary.permanentBytes - emptiedBytes
        // Categories outside the Trash with items removed for good (not moved to the Trash).
        let removedForGood = summary.categories.filter {
            !rowsWordedApart.contains($0.id) && !trashGroup.contains($0.id) && $0.trashCount < $0.count
        }
        let rebuilt = removedForGood.allSatisfy { CleanupCopy.rebuiltByOwner.contains($0.id) }
        if summary.trashCount == 0, emptiedCount == 0 {
            guard cacheCount > 0 else { return "" }
            return rebuilt
                ? L("\(CleanupFormat.bytes(cacheBytes))를 바로 지워요. 앱이 필요할 때 다시 만드는 파일이라 휴지통을 거치지 않아요.", "Permanently delete \(CleanupFormat.bytes(cacheBytes)) without using Trash. Apps regenerate these files as needed.")
                : L("\(CleanupFormat.bytes(cacheBytes))를 휴지통을 거치지 않고 바로 지워요.", "Permanently delete \(CleanupFormat.bytes(cacheBytes)) without using Trash.")
        }
        if cacheCount == 0, emptiedCount == 0 {
            return L("\(CleanupFormat.bytes(summary.trashBytes))를 휴지통으로 옮겨요. 휴지통에서 되돌릴 수 있어요.", "Move \(CleanupFormat.bytes(summary.trashBytes)) to Trash. You can restore these items.")
        }
        var parts: [String] = []
        if cacheCount > 0 {
            let reason = rebuilt ? L("앱이 다시 만드는 파일이라 ", "regenerable ") : ""
            parts.append(L("\(CleanupFormat.count(cacheCount))개 \(CleanupFormat.bytes(cacheBytes))는 \(reason)바로 지워요.", "Permanently delete \(CleanupFormat.count(cacheCount)) \(reason)items \(CleanupFormat.bytes(cacheBytes))."))
        }
        if summary.trashCount > 0 {
            parts.append(L("\(CleanupFormat.count(summary.trashCount))개 \(CleanupFormat.bytes(summary.trashBytes))는 휴지통으로 옮겨서 되돌릴 수 있어요.", "Move \(CleanupFormat.count(summary.trashCount)) items \(CleanupFormat.bytes(summary.trashBytes)) to Trash. You can restore them."))
        }
        if emptiedCount > 0 {
            parts.append(L("휴지통 \(emptiedRows.count)곳의 \(CleanupFormat.count(emptiedCount))개 \(CleanupFormat.bytes(emptiedBytes))를 비워요. 비운 휴지통은 되돌릴 수 없어요.", "Permanently empty \(CleanupFormat.count(emptiedCount)) items \(CleanupFormat.bytes(emptiedBytes)) from \(emptiedRows.count) Trash locations. This cannot be undone."))
        }
        return parts.joined(separator: " ")
    }
}
