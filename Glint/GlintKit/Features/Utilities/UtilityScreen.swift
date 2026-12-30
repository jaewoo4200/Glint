import GlintCore
import SwiftUI

struct UtilityScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.glintPalette) private var p
    @State var panel: UtilityPanel
    @AppStorage("privacy.sharing") private var sharing = false

    var body: some View {
        if sharing {
            VStack {
                Label(L("공유 중 도구 가림", "Tools hidden while sharing"), systemImage: "eye.slash")
                Button(L("닫기", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.frame(minWidth: 420, minHeight: 260)
        } else { tools }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(panel.title).font(.title2.bold())
                Spacer()
                Button(L("닫기", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker(L("도구", "Tools"), selection: $panel) {
                ForEach(UtilityPanel.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            switch panel {
            case .search: QuickSearchView { destination in
                switch destination {
                case .security: panel = .security
                case .assistant: panel = .assistant
                default: model.utilityDestination = destination; dismiss()
                }
            }
            case .security: SecurityStatusView(store: model.security)
            case .assistant: AssistantView(store: model.assistant)
            }
        }
        .padding(24)
        .frame(width: 650, height: 530)
        .foregroundStyle(p.textPrimary)
        .background(.background)
        .onDisappear { model.assistant.cancel() }
    }
}

private struct QuickSearchView: View {
    let navigate: (UtilityDestination) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool
    private var results: [QuickSearchEntry] { QuickSearchEntry.matching(query) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(L("기능 검색 — 캐시, 중복, 복원, 보안…", "Find features — caches, duplicates, restore, security…"), text: $query)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let first = results.first { navigate(first.destination) } }
                .accessibilityLabel(L("기능 검색", "Find features"))
            if results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(results) { entry in
                            Button { navigate(entry.destination) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: entry.symbol).frame(width: 24)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.title).font(.headline)
                                        Text(entry.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.forward")
                                }.padding(10).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            Text(L("Return으로 첫 결과 열기 · 이동 후 직접 검토하고 실행할 수 있어요.", "Return opens the first result. Review and run actions there."))
                .font(.caption).foregroundStyle(.secondary)
        }.onAppear { focused = true }
    }
}

private struct SecurityStatusView: View {
    let store: SecurityStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(L("macOS가 보고하는 네 가지 보호 설정을 읽어요. 악성코드 검사 결과나 Mac 전체의 안전도를 뜻하지는 않아요.", "Shows four macOS security settings. This does not scan for malware or assess overall safety."))
                    .foregroundStyle(.secondary)
                ForEach(SecurityCheck.Kind.allCases, id: \.self) { kind in
                    let check = store.checks.first { $0.kind == kind }
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(title(kind)).font(.headline)
                            Text(detail(kind)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Label(state(check), systemImage: symbol(check)).font(.subheadline)
                    }.padding(12).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                }
                HStack {
                    if store.isChecking { ProgressView().controlSize(.small); Text(L("확인 중…", "Checking…")) }
                    else if let date = store.checks.map(\.checkedAt).max() {
                        Text(L("확인: \(date.formatted(date: .abbreviated, time: .shortened))", "Checked · \(date.formatted(date: .abbreviated, time: .shortened))")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("다시 확인", "Check Again")) { Task { await store.refresh() } }.disabled(store.isChecking)
                }
            }
        }.task { await store.refresh() }
    }
    private func title(_ kind: SecurityCheck.Kind) -> String {
        switch kind { case .gatekeeper: "Gatekeeper"; case .sip: L("시스템 무결성 보호 (SIP)", "System Integrity Protection (SIP)"); case .fileVault: "FileVault"; case .firewall: L("방화벽", "Firewall") }
    }
    private func detail(_ kind: SecurityCheck.Kind) -> String {
        switch kind {
        case .gatekeeper: L("다운로드한 앱의 서명과 신뢰성을 확인해요.", "Checks signatures and trust for downloaded apps.")
        case .sip: L("중요한 시스템 파일을 보호해요. 사용자 앱의 보안과는 별개예요.", "Protects critical system files. User apps have separate protections.")
        case .fileVault: L("시작 디스크의 데이터를 암호화해요. 설정은 개인정보 보호 및 보안에서 확인하세요.", "Encrypts startup disk data. See Privacy & Security.")
        case .firewall: L("들어오는 네트워크 연결을 제한해요. 설정은 시스템 설정 → 네트워크 → 방화벽에 있어요.", "Limits incoming connections. See System Settings → Network → Firewall.")
        }
    }
    private func state(_ check: SecurityCheck?) -> String {
        guard let check else { return L("확인 전", "Not checked") }
        switch check.state { case .enabled: return L("켜짐", "On"); case .disabled: return L("꺼짐", "Off"); case .unknown: return L("확인 불가", "Unavailable") }
    }
    private func symbol(_ check: SecurityCheck?) -> String {
        switch check?.state { case .enabled: "checkmark.shield"; case .disabled: "minus.circle"; default: "questionmark.circle" }
    }
}

private struct AssistantView: View {
    @Environment(AppModel.self) private var model
    @Bindable var store: AssistantStore
    @State private var showConfiguration = false
    private var digest: CleanupDigest { model.cleanupDigest }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox(L("이 Mac에서 만드는 정리 안내", "Local cleanup advice")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(digest.categories.isEmpty ? L("먼저 정리에서 스캔하면 범주별 개수와 용량을 살펴볼 수 있어요.", "Scan in Cleanup to review counts and sizes by category.")
                             : L("\(digest.categories.count)개 범주의 정리 결과가 있어요. 캐시부터 검토하고 필요한 항목만 선택하세요.", "\(digest.categories.count) cleanup categories found. Review caches first and select only what you need."))
                        Text(L("브라우저를 종료한 뒤 캐시를 정리하세요. 백업과 개인 파일은 내용을 확인하고, 휴지통을 비우기 전에는 기록에서 되돌릴 항목이 없는지 살펴보세요.", "Quit browsers before cleaning caches. Check backups and personal files. Review History for anything to restore before emptying Trash."))
                        Button(L("정리 결과로 이동", "View Cleanup results")) { model.utilityDestination = .module(.cleanup); model.utilityPanel = nil }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                Text(L("외부 AI 안내 (선택)", "External AI guidance (optional)")).font(.headline)
                Text(L("API 사용료가 발생할 수 있어요. 검토한 질문과 범주별 개수·용량을 선택한 제공자에게 보내요. 파일명·경로·내용을 자동 수집하지 않아요. 질문에 개인정보를 적지 않도록 주의해 주세요.", "API charges may apply. Your reviewed question and category counts and sizes go to this provider. No names, paths or contents are attached automatically. Omit personal information."))
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 10) {
                    Picker(L("제공자", "Provider"), selection: $store.provider) {
                        ForEach(AssistantProvider.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    TextField(L("사용할 모델 ID", "Model ID"), text: $store.model).textFieldStyle(.roundedBorder)
                    Text(keyStatusText).font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup(L("API 키 설정", "API key settings"), isExpanded: $showConfiguration) {
                        VStack(alignment: .leading, spacing: 8) {
                            SecureField(L("API 키", "API key"), text: $store.keyInput).textFieldStyle(.roundedBorder)
                            HStack {
                                Button(L("키체인에 저장", "Save in Keychain")) { Task { await store.saveKey() } }.disabled(store.keyInput.isEmpty)
                                Button(L("저장된 키 삭제", "Delete saved key")) { Task { await store.removeKey() } }
                            }
                            Text(L("ChatGPT·Claude 구독과 API 결제는 별개예요. 모델 ID는 제공자 콘솔에서 확인해 주세요.", "API fees are separate from ChatGPT and Claude subscriptions. Check model IDs with your provider."))
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.top, 8)
                    }
                    TextField(L("정리에 관해 질문하세요", "Ask about cleanup"), text: $store.question, axis: .vertical)
                        .lineLimit(2...4).textFieldStyle(.roundedBorder)
                    HStack {
                        Menu(L("예시 질문", "Example question")) {
                            ForEach(AssistantQuestion.suggestions, id: \.self) { question in
                                Button(question) { store.question = question }
                            }
                        }
                        Spacer()
                        Text(L("\(store.question.count)/\(AssistantQuestion.maximumLength)자", "\(store.question.count)/\(AssistantQuestion.maximumLength) characters")).font(.caption)
                    }
                    Button(L("전송 내용 검토", "Review before sending")) { store.review(digest) }
                }.disabled(store.isRunning || store.isUpdatingKey)
                if let preview = store.reviewedPreview {
                    GroupBox(L("\(store.provider.title)에 보낼 질문과 요약", "Question and summary for \(store.provider.title)")) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(verbatim: "\(store.provider.title) · \(store.model) · \(preview.utf8.count) B")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if AssistantStore.mayIncludePersonalData(store.reviewedQuestion) {
                                Label(L("질문에서 경로, 이메일 또는 키로 보이는 내용을 발견했습니다. 보내기 전에 지워 주세요.",
                                        "Check your question for paths, email addresses or keys before sending."), systemImage: "exclamationmark.shield")
                                    .font(.callout).foregroundStyle(.orange)
                            }
                            Text(preview).font(.caption.monospaced()).textSelection(.enabled)
                            Text(L("함께 보내는 안내: 한국어로 정리 순서와 주의점을 설명하며, 파일 내용 추측·명령 실행·자동 삭제를 하지 않도록 요청해요.", "Instructions request cleanup steps and warnings in English, without guessing file contents, running commands or deleting files."))
                                .font(.caption).foregroundStyle(.secondary)
                            Button(L("이 내용으로 질문하기", "Send this question")) { store.sendReviewed() }
                                .buttonStyle(.borderedProminent).disabled(store.isRunning)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                }
                if store.isRunning {
                    HStack { ProgressView().controlSize(.small); Text(L("안내 받는 중…", "Getting advice…")); Button(L("취소", "Cancel")) { store.cancel() } }
                }
                if let message = store.message { Text(message).font(.callout).accessibilityAddTraits(.updatesFrequently) }
                if let reply = store.reply {
                    GroupBox(L("AI 안내 · 실행 전 직접 확인하세요", "AI guidance · Review before acting")) {
                        Text(reply).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                }
            }
        }.task(id: store.provider) { await store.refreshKeyStatus() }
    }
    private var keyStatusText: String {
        switch store.keyStatus {
        case .checking: L("API 키 상태 확인 중…", "Checking API key…")
        case .saved: L("키체인에 API 키가 저장되어 있어요.", "API key saved in Keychain.")
        case .absent: L("저장된 API 키가 없어요. 아래에서 설정해 주세요.", "No API key saved. Set one up below.")
        case .unavailable: L("API 키 상태를 확인하지 못했어요. 키체인 접근을 확인해 주세요.", "Can’t check API key. Check Keychain access.")
        }
    }
}
