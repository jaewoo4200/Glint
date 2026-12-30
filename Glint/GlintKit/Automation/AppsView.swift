// Adapted from skjing123-sketch/Effi v0.1.1 · AppsView.swift (used with permission).
import SwiftUI
import GlintAutomationCore

struct AppsView: View {
    @EnvironmentObject var model: AutomationModel
    private var docs: [DocumentSnapshot] { model.showingIdleOnly ? model.idleDocs : model.docs }
    private var apps: [AppRecord] { model.showingIdleOnly ? model.idleApps : model.apps }
    private var connectable: [AppRecord] { model.apps.filter(\.supported) }

    var body: some View {
        HStack {
            Picker(automationText("필터", "Filter"), selection: $model.showingIdleOnly) {
                Text(automationText("전체", "All")).tag(false)
                Text(automationText("유휴 항목", "Idle")).tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 190)
            Spacer()
            Text(automationText("유휴 기준 · \(duration(model.preferences.idleMinutes))", "Idle after \(duration(model.preferences.idleMinutes))")).foregroundStyle(.secondary)
            Button(automationText("기준 변경", "Change threshold")) { model.screen = .settings }
        }
        Panel {
            HStack {
                Head(title: automationText("열린 문서", "Open documents"))
                Badge(title: automationText("\(docs.count)개", "\(docs.count)"))
                Spacer()
                Button(automationText("연결 관리", "Manage connections")) { model.screen = .settings }
            }
            if docs.isEmpty {
                Empty(icon: "doc.on.doc", title: model.showingIdleOnly ? automationText("유휴 상태인 문서가 없습니다", "No idle documents") : automationText("확인한 문서가 없습니다", "No documents found"),
                      hint: automationText("텍스트 편집기, Word, Excel, PowerPoint, Pages, Keynote를 실행하고 연결하세요.", "Open and connect TextEdit, Word, Excel, PowerPoint, Pages or Keynote."))
            } else {
                ForEach(docs) { doc in
                    HStack(spacing: 11) {
                        Symbol(icon: "doc.text")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(doc.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                .help(doc.url?.path ?? doc.name)
                            Note(text: automationText("\(appName(doc)) · 관찰 \(model.ageLabel(doc.id)) · 유휴 \(model.idleLabel(doc.id))", "\(appName(doc)) · Observed \(model.ageLabel(doc.id)) · Idle \(model.idleLabel(doc.id))"))
                            if let reason = doc.reason { Note(text: reason) }
                        }
                        Spacer()
                        if doc.reason != nil { Badge(title: automationText("보호", "Protected"), color: .secondary) }
                        else if doc.modified { Badge(title: automationText("수정됨", "Modified"), color: .orange) }
                        else { Badge(title: automationText("저장됨", "Saved"), color: .aquaGreen) }
                        Button(automationText("저장", "Save")) { model.requestDocument(doc, save: true) }.disabled(!doc.canSave || !model.preferences.allowsControl(doc.appID))
                        Button(automationText("닫기", "Close")) { model.requestDocument(doc, save: false) }.disabled(!doc.canClose || !model.preferences.allowsControl(doc.appID))
                    }
                    if doc.id != docs.last?.id { Divider() }
                }
            }
            ForEach(connectable) { app in
                Divider()
                HStack {
                    Text(app.name).fontWeight(.medium)
                    Note(text: model.connections[app.bundle] ?? automationText("연결 안 됨", "Disconnected"))
                    Spacer()
                    if model.preferences.connected.contains(app.bundle) {
                        Button(automationText("연결 해제", "Disconnect")) { model.disconnect(app.bundle) }
                    } else {
                        Button(automationText("연결", "Connect")) { model.connect(app) }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        Panel {
            HStack {
                Head(title: automationText("실행 중인 앱", "Running apps"))
                Badge(title: automationText("\(apps.count)개", "\(apps.count)"))
                Spacer()
                Badge(title: model.preferences.autoClose ? automationText("자동 종료 켬", "Auto-quit on") : automationText("수동 종료", "Manual quit"), color: .aquaGreen)
            }
            Note(text: automationText("앱을 전환하면 해당 앱의 모든 문서가 사용된 것으로 봅니다. 종료 버튼은 앱에 정상 종료를 요청하며, 앱이 저장 여부를 물을 수 있습니다.", "Switching to an app counts as using all its documents. Quit requests a normal exit. The app may ask to save changes."))
            if apps.isEmpty {
                Empty(icon: "moon", title: automationText("표시할 앱이 없습니다", "No apps to show"), hint: automationText("Glint를 실행한 시점부터 사용 시간을 측정합니다.", "Time is measured from when Glint starts."))
            }
            LazyVStack(spacing: 10) {
                ForEach(apps) { app in
                    HStack(spacing: 11) {
                        appIcon(app)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name).lineLimit(1).fontWeight(.medium)
                            if app.supported && !model.monitored.contains(app.id) {
                                Note(text: automationText("종료 전 문서 연결 필요", "Connect to check documents before quitting"))
                            } else if model.docs.contains(where: { $0.pid == app.pid }) {
                                Note(text: automationText("문서를 모두 닫은 후 종료 가능", "Close all documents before quitting"))
                            } else if model.preferences.quitAllowed.contains(app.bundle) && model.preferences.autoClose {
                                Note(text: automationText("자동 종료 허용", "Allow auto-quit"))
                            }
                        }
                        Spacer()
                        if app.active { Badge(title: automationText("사용 중", "Active"), color: .aquaGreen) }
                        else if model.idle(app.id) { Badge(title: automationText("유휴", "Idle"), color: .orange) }
                        Text(model.idleLabel(app.id)).foregroundStyle(.secondary).monospacedDigit()
                        Button(automationText("종료", "Quit")) { model.requestQuit(app) }.disabled(!model.canQuit(app))
                    }
                    if app.id != apps.last?.id { Divider() }
                }
            }
        }
    }

    private func appName(_ doc: DocumentSnapshot) -> String {
        model.apps.first(where: { $0.pid == doc.pid })?.name ?? doc.appID
    }
}

@MainActor @ViewBuilder
func appIcon(_ record: AppRecord) -> some View {
    if let icon = record.app.icon {
        Image(nsImage: icon).resizable().scaledToFit().frame(width: 32, height: 32)
    } else { Symbol(icon: "macwindow") }
}

struct SettingsView: View {
    @EnvironmentObject var model: AutomationModel
    private enum Rule: String, Identifiable {
        case save, close
        var id: String { rawValue }
    }
    @State private var pending: Rule?

    private func consent(_ option: Rule, _ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { enabled in
            if enabled { pending = option } else { value.wrappedValue = false }
        })
    }

    private let intervals = [15, 30, 60, 120, 240, 480, 720, 1440, 2880, 4320, 10080, 20160, 43200]

    var body: some View {
        Panel {
            Head(title: automationText("문서와 앱 자동화", "Document and app automation"))
            Note(text: automationText("Glint 실행 중 보통 1분마다 확인하며 절전 상태에서는 간격이 늘어납니다. 관찰 시간은 연결하거나 Glint를 다시 실행하면 처음부터 측정합니다.", "Glint checks every minute while running, or less often in low power mode. Observation restarts after reconnecting or relaunching Glint."))
            Divider()
            rule(title: automationText("오래 열린 문서 자동 저장", "Auto-save long-open documents"), icon: "square.and.arrow.down",
                 text: automationText("연결한 앱의 수정된 로컬 문서만 원래 파일에 저장합니다. 사용을 멈춘 뒤 최소 1분을 기다립니다.", "Saves only modified local documents in connected apps, in place, after at least a minute of inactivity."),
                 toggle: consent(.save, $model.preferences.autoSave), interval: $model.preferences.saveMinutes)
            Divider()
            rule(title: automationText("유휴 문서 및 앱 자동 종료", "Close idle documents and quit idle apps"), icon: "moon",
                 text: automationText("연결한 앱의 변경 사항이 없는 문서를 닫습니다. 아래에서 따로 허용한 앱은 열린 문서가 없을 때 종료를 요청합니다.", "Closes unmodified documents in connected apps. Only approved apps with no open documents receive quit requests."),
                 toggle: consent(.close, $model.preferences.autoClose), interval: $model.preferences.idleMinutes)
        }
        .alert(item: $pending) { option in
            let saving = option == .save
            return Alert(title: Text(saving ? automationText("문서 자동 저장을 켤까요?", "Turn on auto-save?") : automationText("자동 종료를 켤까요?", "Turn on automatic closing?")),
                         message: Text(saving
                             ? automationText("연결한 앱의 수정된 로컬 문서를 설정한 시간 이후 원본에 저장합니다. 저장 전 상태를 Glint에서 복구할 수 없습니다.", "Glint will save modified local documents in connected apps to their original files after the chosen interval. Glint cannot undo a save.")
                             : automationText("연결한 앱에서 변경 사항이 없는 유휴 문서를 닫고, 따로 허용한 앱에 종료를 요청합니다.", "Close unchanged, idle documents in connected apps and request that approved apps quit.")),
                         primaryButton: .default(Text(automationText("켜기", "Turn On"))) {
                             if saving { model.preferences.autoSave = true }
                             else { model.preferences.autoClose = true }
                         }, secondaryButton: .cancel(Text(automationText("취소", "Cancel"))))
        }

        Panel {
            Head(title: automationText("문서 앱 연결 · 실험적 기능", "Document connections · Experimental"))
            Note(text: automationText("연결하면 상태만 읽습니다. 앱별로 제어를 허용하면 기존 자동화 규칙도 적용되며 원본이 변경될 수 있습니다. 복사본으로 먼저 확인하세요.", "Connections start read-only. Allowing control enables existing rules and can modify originals. Test with copies first."))
            Note(text: automationText("앱을 실행한 뒤 연결을 누르면 macOS가 자동화 권한을 요청할 수 있습니다. 이름 없는 문서, 지원하지 않는 형식과 클라우드 경로는 보호합니다.", "Start the app and choose Connect. macOS may request permission. Untitled documents, unsupported formats and cloud paths are protected."))
            ForEach(DocumentAdapter.supported) { item in
                let app = model.apps.first { $0.bundle == item.id }
                let connected = model.preferences.connected.contains(item.id)
                HStack(spacing: 11) {
                    if let app { appIcon(app) }
                    else { Symbol(icon: "doc", color: .secondary) }
                    Text(item.name).frame(width: 110, alignment: .leading)
                    Note(text: model.connections[item.id] ?? (app == nil ? (connected ? automationText("연결 설정됨 · 실행 대기", "Configured · Waiting for app") : automationText("실행 대기", "Waiting for app")) : automationText("연결 안 됨", "Disconnected")))
                    Spacer()
                    if connected {
                        Toggle(automationText("제어 허용", "Allow control"), isOn: Binding(
                            get: { model.preferences.allowsControl(item.id) },
                            set: { model.preferences.allowControl($0, for: item.id) }
                        )).toggleStyle(.switch).controlSize(.small).disabled(model.busy != nil)
                        Button(automationText("연결 해제", "Disconnect")) { model.disconnect(item.id) }
                    } else {
                        Button(automationText("연결", "Connect")) { if let app { model.connect(app) } }.disabled(app == nil)
                    }
                }
            }
        }
        Panel {
            Head(title: automationText("앱 자동 종료 허용 목록", "Apps allowed to quit automatically"))
            Note(text: automationText("계산기와 사전, 연결한 문서 앱만 허용할 수 있습니다. 브라우저와 작업 중인 개발 도구 등은 수동으로 종료할 수 있습니다.", "Only Calculator, Dictionary and connected document apps are eligible. Browsers and development tools can be closed manually."))
            ForEach(quitOptions, id: \.id) { option in
                Toggle(option.name, isOn: Binding(get: {
                    model.preferences.quitAllowed.contains(option.id)
                }, set: { on in
                    if on { model.preferences.quitAllowed.insert(option.id) }
                    else { model.preferences.quitAllowed.remove(option.id) }
                }))
            }
        }
        Panel {
            Head(title: automationText("로컬 데이터", "Local data"))
            Note(text: automationText("설정, 최근 활동 120건과 마지막 분류 20회의 경로 및 복원 정보를 이 Mac에 보관합니다. 문서 본문은 수집하지 않습니다.", "Settings, 120 recent events and recovery paths for the last 20 sorting batches stay on this Mac. Document contents are never collected."))
            Note(text: automationText("Glint 자동화 · Effi 0.1.1 기반", "Glint Automation · Based on Effi 0.1.1"))
        }
    }

    private struct QuitOption { let id: String; let name: String }
    private var quitOptions: [QuitOption] {
        [QuitOption(id: "com.apple.calculator", name: automationText("계산기", "Calculator")), QuitOption(id: "com.apple.Dictionary", name: automationText("사전", "Dictionary"))] +
            DocumentAdapter.supported.filter { model.preferences.connected.contains($0.id) }
            .map { QuitOption(id: $0.id, name: $0.name) }
    }

    private func rule(title: String, icon: String, text: String, toggle: Binding<Bool>,
                      interval: Binding<Int>) -> some View {
        HStack(spacing: 12) {
            Symbol(icon: icon)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.semibold)
                Note(text: text)
            }
            Spacer()
            Picker(title + automationText(" 기준", " threshold"), selection: interval) {
                ForEach(intervals, id: \.self) { value in Text(duration(value)).tag(value) }
            }.labelsHidden().frame(width: 113)
            Toggle(title, isOn: toggle).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}
