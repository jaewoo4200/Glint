import GlintCore
import SwiftUI

/// 설정 › 일반 › "관리자 작업" (DECISIONS D8-1): the privileged helper's state by shape + word, the one action that state
/// allows (등록 / 시스템 설정에서 허용 / 연결 확인) with 해제 beside it once registered, and what the helper is for. Every
/// button calls HelperStore; the state re-reads whenever Glint becomes active (the approval happens in System Settings).
struct SettingsHelperSection: View {
    let helper: HelperStore

    var body: some View {
        Section {
            LabeledContent {
                SettingsHelperStatus(status: helper.status)
            } label: {
                Text(L("관리자 헬퍼", "Admin helper"))
                Text(SettingsHelperText.purpose)
            }
            if case .unavailable = helper.status {
                Text(SettingsHelperText.unavailable)
                    .font(GlintTheme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            if let ping = helper.lastPing {
                LabeledContent(L("연결 확인", "Check Connection")) {
                    Text(SettingsHelperText.ping(ping))
                }
            }
            // The action row only when there is something to put in it: a Glint without the helper offers no action,
            // and an empty row would leave a blank cell in the grouped Form.
            if hasActionRow {
                HStack(spacing: GlintTheme.Space.s) {
                    Spacer()
                    if helper.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(L("처리하는 중", "Processing"))
                    }
                    switch helper.status {
                    case .notRegistered:
                        Button(L("등록", "Register")) { Task { await helper.register() } }
                    case .requiresApproval:
                        Button(L("해제", "Unregister")) { Task { await helper.unregister() } }
                        Button(L("시스템 설정에서 허용", "Allow in System Settings")) { Task { await helper.openApprovalSettings() } }
                    case .enabled:
                        Button(L("해제", "Unregister")) { Task { await helper.unregister() } }
                        Button(L("연결 확인", "Check Connection")) { Task { await helper.ping() } }
                    case .unavailable:
                        EmptyView()
                    }
                }
                .disabled(helper.isBusy)
            }
        } header: {
            Text(L("관리자 작업", "Administrator actions"))
        } footer: {
            Text(SettingsHelperText.footer(helper.status))
        }
    }

    /// Every state but "사용할 수 없음" has a button; that one has a row only while something is in progress.
    private var hasActionRow: Bool {
        if case .unavailable = helper.status { return helper.isBusy }
        return true
    }
}

/// The helper's state by shape + words (DESIGN.md §8), like SettingsAccessStatus: in use ✓, not registered (dashed
/// circle), and the two states that wait on something outside Glint (approval in System Settings, a build without the
/// helper) the one "needs attention" shape, exclamationmark.circle.fill in warning ink. hand.raised.fill stays
/// "직접 골라 주세요" alone.
struct SettingsHelperStatus: View {
    let status: HelperStatus
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let (symbol, ink): (String, Color) = switch status {
        case .notRegistered: ("circle.dashed", p.textSecondary)
        case .requiresApproval: ("exclamationmark.circle.fill", p.warningText)
        case .enabled: ("checkmark.circle.fill", p.accentText)
        case .unavailable: ("exclamationmark.circle.fill", p.warningText)
        }
        let text = SettingsHelperText.status(status)
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(ink)
                .contentTransition(a.reduceMotion ? .opacity : .symbolEffect(.replace))
            Text(text)
                .foregroundStyle(status == .requiresApproval ? p.warningText : p.textPrimary)
                .contentTransition(.opacity)
        }
        .font(GlintTheme.Typography.body.weight(.semibold))
        .animation(.easeOut(duration: GlintTheme.Motion.quick), value: status)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("관리자 헬퍼 \(text)", "Admin helper \(text)"))
    }
}

enum SettingsHelperText {
    static let purpose = L("DNS 캐시 비우기, Spotlight 재색인, /Library의 백그라운드 항목, 관리자 소유 앱 삭제에 필요해요. ", "Required for DNS, Spotlight, /Library background items and admin-owned apps. ")
        + L("Glint가 서명한 요청만 받고, 정해진 종류 밖의 일은 하지 않아요.", "Only signed Glint requests for supported actions are accepted.")
    static let unavailable = L("이 Glint에는 관리자 헬퍼가 들어 있지 않아요. 서명된 Glint에서만 쓸 수 있어요.", "This build lacks the admin helper. A signed version with the helper is required.")

    static func status(_ status: HelperStatus) -> String {
        switch status {
        case .notRegistered: L("등록 안 됨", "Not registered")
        case .requiresApproval: L("승인 기다리는 중", "Awaiting approval")
        case .enabled: L("사용 중", "In use")
        case .unavailable: L("사용할 수 없음", "Unavailable")
        }
    }

    static func footer(_ status: HelperStatus) -> String {
        switch status {
        case .notRegistered: L("등록하면 시스템 설정의 로그인 항목에서 Glint를 한 번 허용해 주세요. 관리자 암호는 묻지 않아요.", "After registration, allow Glint in Login Items. Registration does not request an admin password.")
        case .requiresApproval: L("시스템 설정 › 일반 › 로그인 항목 및 확장 프로그램에서 Glint를 켜면 돌아왔을 때 바로 반영돼요.", "Enable Glint in System Settings › General › Login Items & Extensions, then return.")
        case .enabled: L("해제하면 관리자 작업은 다시 보기만 해요. 이미 한 작업은 그대로예요.", "Unregistering makes admin actions view-only. Previous changes remain.")
        case .unavailable: L("관리자 작업 없이도 나머지 기능은 그대로 써요.", "Other features work without administrator actions.")
        }
    }

    static func ping(_ outcome: HelperReply.Outcome) -> String {
        switch outcome {
        case .ok, .items, .entries: L("응답했어요 · 관리자 권한으로 동작해요", "Connected · Running as administrator")
        case .refused: L("요청을 거절했어요", "Request denied")
        case .failed: L("응답하지 않았어요 · 해제했다가 다시 등록해 보세요", "No response · Try unregistering and registering again")
        }
    }
}
