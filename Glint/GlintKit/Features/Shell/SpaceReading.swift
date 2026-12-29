import GlintCore
import Foundation

/// Always read a fresh value on both sides of the same operation. Changes from other
/// processes, snapshots and delayed reclamation can make the signed delta negative.
enum SpaceReading {
    static func delta(before: ByteCount?, after: ByteCount?) -> ByteCount? {
        guard let before, let after, before >= 0, after >= 0 else { return nil }
        return after - before
    }

    static func summary(before: ByteCount?, after: ByteCount?) -> String {
        guard let change = delta(before: before, after: after) else {
            return L("시동 디스크 여유 공간 변화를 측정하지 못했어요", "Startup disk change unavailable")
        }
        let sign = change == 0 ? "" : (change > 0 ? "+" : "−")
        let amount = sign + CleanupFormat.bytes(abs(change))
        return L("시동 디스크 여유 공간 \(amount) · 다른 앱의 변화 포함",
                 "Startup disk free space \(amount) · Includes other activity")
    }

    static func trash(_ bytes: ByteCount) -> String {
        let amount = CleanupFormat.bytes(bytes)
        return L("휴지통으로 이동 \(amount) · 비우기 전까지 공간을 차지해요",
                 "Moved to Trash \(amount) · Still on disk until emptied")
    }
}
