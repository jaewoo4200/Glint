import Foundation
import GlintCore

/// Every word of 설정 › 일반 › Glint 제거 and its sheet (polite "-요" form, Korean only).
enum SettingsSelfRemovalCopy {
    static let header = L("Glint 제거", "Remove Glint")
    static let optionTitle = L("설정과 기록도 지우기", "Also remove settings and history")
    static let optionDetail = L("환경설정, 무시 목록, 30일 삭제 기록, 캐시를 함께 휴지통으로 옮겨요.", "Move preferences, Ignore List, cleanup logs and caches to Trash.")
    static let button = L("Glint 제거…", "Remove Glint…")
    static let footer = L("관리자 헬퍼 등록과 도우미 키를 지우고 Glint를 휴지통으로 옮긴 뒤 종료해요. 무엇을 지우는지 먼저 보여 드려요.", "Review the plan, unregister the admin helper, remove assistant keys, move Glint to Trash and quit.")
    static let busyFooter = L("다른 작업이 끝난 뒤에 제거할 수 있어요.", "Wait for other tasks to finish.")

    static let confirmTitle = L("Glint를 제거할까요?", "Remove Glint?")
    static let confirmButton = L("제거하고 종료", "Remove and Quit")
    static let runningTitle = L("Glint를 제거하는 중이에요", "Removing Glint")
    static let quittingTitle = L("Glint를 종료하는 중이에요", "Quitting Glint")
    static let quittingMessage = L("모두 정리했어요. 휴지통으로 옮긴 항목은 휴지통에서 다시 꺼낼 수 있어요.", "Cleanup complete. Recover moved items from Trash.")
    static let failedTitle = L("일부를 지우지 못했어요", "Some items could not be removed")
    static let failedMessage = L("Glint는 종료하지 않았어요. 아래 항목이 남아 있어요. 항목마다 할 일을 확인해 주세요.", "Glint is still open. Review the remaining items and instructions below.")
    static let close = L("닫기", "Close")
    static let interruptedTitle = L("제거가 중간에 멈췄어요", "Removal interrupted")
    static let interruptedMessage = L("Glint는 종료하지 않았어요. 아래는 멈추기 전에 정리한 항목이에요. 남은 항목은 다시 제거해 주세요.", "Glint is still open. Completed actions are shown below. Retry remaining items.")
    static let sizeUnknown = L("크기를 알 수 없어요", "Size unknown")

    /// The item's size, or 크기를 알 수 없어요 when the folder could not be measured.
    static func size(_ item: SelfRemovalItem) -> String { item.sizeUnknown ? sizeUnknown : ByteCountText.text(item.bytes) }

    /// The items' size together, or 크기를 알 수 없어요 when any of them could not be measured (the sum would be short).
    static func size(of items: [SelfRemovalItem]) -> String {
        items.contains(where: \.sizeUnknown) ? sizeUnknown : ByteCountText.text(items.reduce(0) { $0 + $1.bytes })
    }

    static func confirmMessage(_ plan: SelfRemovalPlan) -> String {
        let data = plan.options.removeSettingsAndHistory
            ? L("설정과 기록도 휴지통으로 옮겨서, 기록 화면에서 되돌리던 내역도 함께 사라져요.", "Moving settings and history to Trash also removes the records used for restoring files.")
            : L("설정과 기록(되돌리기 내역 포함)은 그대로 남겨 둬요.", "Keep settings and history, including restore records.")
        return L("아래 항목을 정리한 뒤 Glint를 종료해요. \(data) ", "Glint will quit after the actions below. \(data) ") + confirmHint(plan) + "."
    }

    /// What can and cannot be undone: the confirm button's VoiceOver hint and the message's last sentence. Most of the
    /// run goes to the Trash; unregistering the helper and deleting the keys cannot be undone, so each is named only
    /// when this plan does it, and with neither the sentence ends after the Trash clause.
    static func confirmHint(_ plan: SelfRemovalPlan) -> String {
        let irreversible = [plan.unregistersHelper ? L("헬퍼 해제", "Unregister helper") : nil, plan.assistantKeys.isEmpty ? nil : L("키 삭제", "Delete keys")]
            .compactMap { $0 }
        guard !irreversible.isEmpty else { return trashUndoable + L("어요", ".") }
        return trashUndoable + L("지만, ", ", but ") + irreversible.joined(separator: L("와 ", " and ")) + L("는 되돌릴 수 없어요", " cannot be undone")
    }

    private static let trashUndoable = L("휴지통으로 옮긴 항목은 다시 꺼낼 수 있", "Items in Trash can be restored")

    static func name(_ kind: SelfRemovalItemKind) -> String {
        switch kind {
        case .supportFolder: L("설정과 기록 폴더", "Settings and history folder")
        case .caches: L("캐시", "Caches")
        case .httpStorage: L("네트워크 저장소", "Network storage")
        case .savedState: L("창 복원 상태", "Window state")
        case .preferences: L("환경설정 파일", "Preference file")
        case .appBundle: L("Glint 앱", "Glint app")
        }
    }

    static func skip(_ reason: SelfRemovalSkip) -> String {
        switch reason {
        case .developmentBuild: L("개발 빌드라서 휴지통으로 옮기지 않아요.", "Development build. Not moved.")
        case .translocated: L("격리된 사본에서 실행 중이에요. 응용 프로그램 폴더의 Glint를 직접 옮겨 주세요.", "Running a translocated copy. Move Glint from Applications manually.")
        case .notAnAppBundle: L("앱 번들에서 실행하지 않아서 옮기지 않아요.", "Not running from an app bundle. No move.")
        case .notGlint: L("번들 식별자가 달라서 옮기지 않아요.", "Bundle identifier differs. Not moved.")
        case .vanished: L("찾지 못했어요. 이미 옮겨졌을 수 있어요.", "Missing. It may already have moved.")
        }
    }

    static func refusal(_ refusal: SelfRemovalRefusal) -> String {
        switch refusal {
        case .outsideAllowList: L("허용된 위치가 아니라서 건드리지 않았어요.", "Outside allowed locations. Untouched.")
        case .symlink: L("심볼릭 링크라서 건드리지 않았어요.", "Symbolic link left in place.")
        case .changed: L("확인한 뒤에 바뀌어서 건드리지 않았어요.", "Changed after review. Untouched.")
        case .dataless: L("iCloud에만 있는 항목이라 건드리지 않았어요.", "Cloud-only item left in place.")
        case .outsideTestFixture: L("테스트 범위 밖이라 건드리지 않았어요.", "Outside the test area. Untouched.")
        case .unreadable: L("읽을 수 없어서 건드리지 않았어요.", "Unreadable. Left in place.")
        }
    }

    static func failure(_ failure: SelfRemovalFailure) -> String {
        switch failure {
        case .refused(let r): refusal(r)
        case .helperStillRegistered: L("아직 등록되어 있어요. 시스템 설정 › 로그인 항목에서 꺼 주세요.", "Still registered. Disable in System Settings › Login Items.")
        case .helperUnconfirmed: L("해제됐는지 확인하지 못했어요. 시스템 설정 › 로그인 항목에서 확인해 주세요.", "Couldn’t confirm. Check System Settings › Login Items.")
        case .keychain: L("키체인에서 지우지 못했어요.", "Couldn’t delete from Keychain.")
        case .trash: L("휴지통으로 옮기지 못했어요. 직접 휴지통으로 옮겨 주세요.", "Move failed. Move the item to Trash manually.")
        }
    }

    static func subject(_ subject: SelfRemovalResult.Subject) -> String {
        switch subject {
        case .helper: L("관리자 헬퍼", "Admin helper")
        case .assistantKey(let provider): L("\(provider.title) 도우미 키", "\(provider.title) assistant key")
        case .notices: L("보낸 알림", "Delivered notifications")
        case .preferencesDomain: L("환경설정 값", "Preferences")
        case .item(let kind): name(kind)
        }
    }

    static func keys(_ providers: [AssistantProvider]) -> String { L("도우미 키 \(providers.count)개 삭제", "Delete \(providers.count) assistant keys") }
    static func keyNames(_ providers: [AssistantProvider]) -> String { providers.map(\.title).joined(separator: " · ") }
    static let helperRow = L("관리자 헬퍼 등록 해제", "Unregister admin helper")
    static let irreversible = L("되돌릴 수 없어요", "Cannot be undone")
    static let noticesRow = L("보낸 알림 거두기", "Withdraw notifications")
    static let quitRow = L("Glint 종료", "Quit Glint")
    static func keptRow(_ count: Int) -> String { L("설정과 기록 \(count)곳은 남겨요", "Keep \(count) settings and history locations") }
    static let keptDetail = L("다시 설치하면 이전 설정 그대로 시작해요.", "Reinstalling will restore your previous settings.")
    static let bundleKept = L("Glint 앱은 그대로 둬요", "Leave the Glint app in place")

    static func step(_ step: SelfRemovalStep?) -> String {
        switch step {
        case .helper, nil: L("관리자 헬퍼 등록을 해제하는 중이에요", "Unregistering admin helper")
        case .assistantKeys: L("도우미 키를 지우는 중이에요", "Deleting assistant keys")
        case .notices: L("보낸 알림을 거두는 중이에요", "Withdrawing notifications")
        case .data: L("설정과 기록을 휴지통으로 옮기는 중이에요", "Moving settings and history to Trash")
        case .appBundle: L("Glint 앱을 휴지통으로 옮기는 중이에요", "Moving Glint to Trash")
        case .quit: L("종료하는 중이에요", "Quitting")
        }
    }

    /// "~/Library/Caches/…": the home folder as a tilde.
    static func path(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}
