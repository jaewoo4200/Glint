import Foundation
import GlintCore
@testable import GlintFeatures
import Testing

/// AlertRules: when a low-space or Trash-size notice is posted and withdrawn, as pure functions.
@Suite struct AlertRulesTests {
    static let gb: ByteCount = 1_000_000_000
    static let at = Date(timeIntervalSince1970: 1_793_163_600)

    static func settings(lowOn: Bool = true, lowGB: Int = 20, trashOn: Bool = true, trashGB: Int = 5) -> AlertSettings {
        AlertSettings(lowSpaceOn: lowOn, lowSpaceThresholdGB: lowGB, trashOn: trashOn, trashThresholdGB: trashGB)
    }

    static func trash(_ bytes: ByteCount, items: Int = 4) -> TrashReading {
        TrashReading(outcome: .measured(bytes: bytes, itemCount: items, truncated: false), measuredAt: at)
    }

    @Test("thresholds: free space strictly under, a Trash strictly over, in decimal gigabytes")
    func thresholds() {
        #expect(AlertRules.isLowSpace(free: 20 * Self.gb - 1, thresholdGB: 20))
        #expect(!AlertRules.isLowSpace(free: 20 * Self.gb, thresholdGB: 20))
        #expect(AlertRules.isTrashOver(bytes: 5 * Self.gb + 1, thresholdGB: 5))
        #expect(!AlertRules.isTrashOver(bytes: 5 * Self.gb, thresholdGB: 5))
    }

    @Test("first crossing posts once; staying over posts nothing more")
    func postOnce() {
        let first = AlertRules.evaluate(settings: Self.settings(), diskFree: 12_400_000_000, trash: Self.trash(Self.gb),
                                        active: [], canPost: true)
        #expect(first.active == [.lowDiskSpace])
        #expect(first.steps.count == 1)
        guard case .post(let notice) = first.steps.first else {
            Issue.record("expected a post")
            return
        }
        #expect(notice.kind == .lowDiskSpace)
        #expect(notice.title == "여유 공간이 부족해요")
        #expect(notice.body == "시동 디스크에 12.4 GB 남았어요. 정리에서 비울 수 있는 항목을 찾아 보세요.")

        let again = AlertRules.evaluate(settings: Self.settings(), diskFree: 10_000_000_000, trash: Self.trash(Self.gb),
                                        active: first.active, canPost: true)
        #expect(again.steps.isEmpty)
        #expect(again.active == [.lowDiskSpace])
    }

    @Test("back under the threshold withdraws, and the next crossing posts again")
    func clearsAndRearms() {
        let cleared = AlertRules.evaluate(settings: Self.settings(), diskFree: 40 * Self.gb, trash: nil,
                                          active: [.lowDiskSpace], canPost: true)
        #expect(cleared.steps == [.withdraw(.lowDiskSpace)])
        #expect(cleared.active.isEmpty)
        let again = AlertRules.evaluate(settings: Self.settings(), diskFree: 2 * Self.gb, trash: nil,
                                        active: cleared.active, canPost: true)
        #expect(again.active == [.lowDiskSpace])
        #expect(again.steps.count == 1)
    }

    @Test("a Trash over its threshold: 휴지통이 3.2 GB예요, nothing deleted")
    func trashNotice() {
        let out = AlertRules.evaluate(settings: Self.settings(), diskFree: 100 * Self.gb, trash: Self.trash(3_200_000_000),
                                      active: [], canPost: true)
        #expect(out.steps.isEmpty)    // 3.2 GB is under the default 5 GB
        let over = AlertRules.evaluate(settings: Self.settings(trashGB: 2), diskFree: 100 * Self.gb,
                                       trash: Self.trash(3_200_000_000), active: [], canPost: true)
        #expect(over.steps == [.post(UserNotice(kind: .trashSize, title: "휴지통이 3.2 GB예요",
                                                body: "비울지 Glint에서 확인해 주세요."))])
        #expect(over.active == [.trashSize])
    }

    @Test("a switch turned off withdraws its active kind and posts nothing")
    func switchedOff() {
        let out = AlertRules.evaluate(settings: Self.settings(lowOn: false), diskFree: Self.gb, trash: nil,
                                      active: [.lowDiskSpace], canPost: true)
        #expect(out.steps == [.withdraw(.lowDiskSpace)])
        #expect(out.active.isEmpty)
        let never = AlertRules.evaluate(settings: Self.settings(lowOn: false, trashOn: false), diskFree: Self.gb,
                                        trash: Self.trash(50 * Self.gb), active: [], canPost: true)
        #expect(never.steps.isEmpty && never.active.isEmpty)
    }

    @Test("a Trash that cannot be read neither posts nor clears")
    func unreadableTrash() {
        for outcome in [TrashReading.Outcome.needsFullDiskAccess, .unreadable(posixCode: EACCES)] {
            let reading = TrashReading(outcome: outcome, measuredAt: Self.at)
            #expect(AlertRules.isOver(.trashSize, settings: Self.settings(trashGB: 1), diskFree: nil, trash: reading) == nil)
            let fresh = AlertRules.evaluate(settings: Self.settings(trashGB: 1), diskFree: nil, trash: reading,
                                            active: [], canPost: true)
            #expect(fresh.steps.isEmpty && fresh.active.isEmpty)
            let kept = AlertRules.evaluate(settings: Self.settings(trashGB: 1), diskFree: nil, trash: reading,
                                           active: [.trashSize], canPost: true)
            #expect(kept.steps.isEmpty && kept.active == [.trashSize])
        }
    }

    @Test("without permission nothing is posted and nothing is marked, so allowing later still notifies")
    func noPermission() {
        let denied = AlertRules.evaluate(settings: Self.settings(), diskFree: Self.gb, trash: nil, active: [], canPost: false)
        #expect(denied.steps.isEmpty && denied.active.isEmpty)
        let allowed = AlertRules.evaluate(settings: Self.settings(), diskFree: Self.gb, trash: nil, active: denied.active,
                                          canPost: true)
        #expect(allowed.active == [.lowDiskSpace])
    }
}
