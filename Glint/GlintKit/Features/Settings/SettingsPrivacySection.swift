import GlintCore
import SwiftUI
import AppKit

/// Reports are generated from a small allow-list. No scan, error, environment or log text is attached.
enum SupportSummary {
    static func make(version: String?, build: String?, system: OperatingSystemVersion) -> String {
        let version = version?.wholeMatch(of: /[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}/) != nil ? version : nil
        let build = build?.wholeMatch(of: /[0-9]{1,9}/) != nil ? build : nil
        return "Glint \(version ?? "—") (\(build ?? "—")) · macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    }

    static func diagnostics(preset: CleanupPreset, access: FullDiskAccessStatus, history: Bool?, update: ReleaseStore.State) -> String {
        let status: String
        switch update {
        case .idle: status = "idle"
        case .checking: status = "checking"
        case .failed: status = "failed"
        case .noStableRelease: status = "no-stable-release"
        case .current: status = "current"
        case .available: status = "available"
        }
        let historyState = history.map { $0 ? "incomplete" : "ok" } ?? "unchecked"
        return [current, "Distribution \(GlintRelease.current.label) · arm64",
                "Cleanup \(preset.rawValue) · Disk access \(access.rawValue)",
                "History \(historyState) · Update \(status)"].joined(separator: "\n")
    }

    static var current: String {
        make(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
             build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
             system: ProcessInfo.processInfo.operatingSystemVersion)
    }
}

struct SettingsPrivacySection: View {
    @AppStorage("privacy.hidePaths") private var hidePaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    @AppStorage("privacy.hideHistory") private var hideHistory = false
    @Environment(AppModel.self) private var model
    var body: some View {
        Section(L("개인정보 및 오류 제보", "Privacy & Feedback")) {
            Toggle(L("검사 및 정리 중 경로 가리기", "Hide paths during scans and cleanup"), isOn: $hidePaths)
            Toggle(L("정리 기록에서 이름과 경로 가리기", "Hide names and paths in history"), isOn: $hideHistory)
            Toggle(L("화면 공유 모드", "Screen sharing mode"), isOn: $sharing)
            Text(L("공유 전에 켜세요. 점검과 검사 진행 상황은 남기고 파일 목록, 자동화, 기록과 도구를 가립니다. 다른 앱과 시스템 창은 가리지 않습니다.",
                   "Turn on before sharing. Keeps scan progress visible and hides lists, automation, history and tools. Other apps and system dialogs stay visible."))
                .font(.caption).foregroundStyle(.secondary)
            Text(L("정리 기록에는 파일 경로가 포함되며 이 Mac에 저장돼요. AI 도우미는 보내기 전에 검토한 질문과 정리 요약을 선택한 업체에 전송해요.", "Local history includes file paths. The AI assistant sends your reviewed question and summary to your chosen provider."))
            Link(L("개인정보 처리 안내", "Privacy Notice"), destination: URL(string: "https://github.com/jaewoo4200/Glint/blob/main/PRIVACY.md")!)
            DisclosureGroup(L("공개 이슈로 문제 알리기", "Report a problem publicly")) {
                Text(L("아래 진단 요약을 검토한 뒤 필요한 부분만 복사하세요. 파일명과 경로, 로그, API 키는 포함하지 않아요.", "Review and copy only the details you want to share. It excludes names, paths, logs and API keys."))
                let summary = SupportSummary.diagnostics(preset: model.settings.preset, access: model.fullDiskAccess,
                    history: model.history.hasLoaded ? model.history.incomplete : nil, update: model.updates.state)
                Text(verbatim: summary).textSelection(.enabled).font(.body.monospacedDigit())
                Button(L("익명 진단 요약 복사", "Copy anonymous diagnostics")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(summary, forType: .string)
                }
                Text(L("제보 내용과 첨부 파일은 누구나 볼 수 있어요. 직접 추가한 개인정보는 제출 전에 가려 주세요.", "Anyone can see your issue and attachments. Redact personal details before posting."))
                Link(L("GitHub에서 빈 이슈 열기", "Open a blank GitHub issue"), destination: URL(string: "https://github.com/jaewoo4200/Glint/issues/new")!)
            }
        }
    }
}
