import GlintCore
import SwiftUI

/// Settings scene root (DESIGN.md §10.13): system `Form` + `.formStyle(.grouped)` in the system Settings window,
/// tabs 일반 · 무시 목록 · 알림 · 메뉴 막대. No backdrop, no glass, no halos (the scene passes `halos: false`); toggles
/// and pickers take the AccentColor asset. The store is the app's (`model.settings`), so the first frame already has
/// its values and the shell reads the same "영어 병기".
public struct SettingsScreen: View {
    enum Tab: String, Hashable { case general, ignoreList, alerts, menuBar }

    @Environment(AppModel.self) private var model
    @State private var tab: Tab = .general

    public init() {}

    public var body: some View {
        TabView(selection: $tab) {
            SettingsGeneralTab(settings: model.settings)
                .frame(width: 560, height: 540)
                .tabItem { Label(L("일반", "General"), systemImage: "gearshape") }
                .tag(Tab.general)

            SettingsIgnoreListTab()
                .frame(width: 560, height: 480)
                .tabItem { Label(L("무시 목록", "Ignore List"), systemImage: "eye.slash") }
                .tag(Tab.ignoreList)

            // Tall enough for the longest state (Full Disk Access missing adds the Trash's "전체 디스크 접근 필요" row, about
            // 67 pt): 지금 확인 and the 상태 footer are never cut at the window's bottom edge.
            SettingsAlertsTab(settings: model.settings)
                .frame(width: 560, height: 540)
                .tabItem { Label(L("알림", "Alerts"), systemImage: "bell") }
                .tag(Tab.alerts)

            SettingsMenuBarTab()
                .frame(width: 560, height: 540)
                .tabItem { Label(L("메뉴 막대", "Menu Bar"), systemImage: "menubar.rectangle") }
                .tag(Tab.menuBar)
        }
        // Another screen may have written a value since the window last opened.
        .onAppear { model.settings.reload() }
    }
}

// MARK: - 일반

struct SettingsGeneralTab: View {
    @Bindable var settings: SettingsStore
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a
    @State private var expandedGroups: Set<String> = []
    @Environment(\.appearsActive) private var appearsActive
    @State private var checkingAccess = false
    @AppStorage("display.language") private var language = "system"

    var body: some View {
        Form {
            ReleaseSettings(updates: model.updates)
            Section(L("표시", "Appearance")) {
                GlintLookPicker()
                Picker("언어 · Language", selection: $language) {
                    Text(L("시스템 · System", "System")).tag("system")
                    Text("한국어").tag("ko")
                    Text("English").tag("en")
                }
                Text(L("변경 후 Glint를 다시 실행하세요. Restart Glint to apply.", "Restart Glint to apply."))
                    .font(.caption).foregroundStyle(.secondary)
                if !GlintLanguage.english {
                Toggle(isOn: $settings.showEnglishLabels) {
                    Text(L("영어 병기", "Show English labels"))
                    Text(L("사이드바의 모듈 이름과 화면 위 작은 머리글에 영어 이름을 함께 보여 줘요. 꺼 두면 한국어만 보여요.", "Add English labels to sidebar items and headings."))
                }
                }
            }

            SettingsHelperSection(helper: model.helper)

            Section(L("정리 방식", "Cleanup method")) {
                Picker(L("점검 및 정리의 정크 파일", "Junk in Checkup & Cleanup"), selection: $settings.preset) {
                    Text(L("안전", "Safe")).tag(CleanupPreset.safe)
                    Text(L("표준", "Standard")).tag(CleanupPreset.standard)
                    Text(L("고급", "Advanced")).tag(CleanupPreset.advanced)
                }.pickerStyle(.segmented)
                Text(L("정크 파일에 적용돼요. 안전은 휴지통 이동만 허용해요. 표준은 일부 재생성 가능한 캐시를 바로 삭제해요. 고급은 도구 실행과 휴지통 비우기도 허용해요. 실행 전 목록을 확인하세요.",
                       "Applies to junk files. Safe only moves them to Trash. Standard may delete selected rebuildable caches. Advanced also allows cleanup tools and emptying Trash. Review before confirming."))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if settings.preset == .advanced {
                Toggle(isOn: $settings.includeTrashInRecommended) {
                    Text(L("추천 정리에 휴지통 포함", "Include Trash in recommendations"))
                    Text(L("휴지통 비우기를 추천 선택에 넣어요. Glint가 최근 30일 안에 옮긴 항목은 빼요.", "Recommend emptying Trash. Exclude items moved by Glint in the last 30 days."))
                }
                Text(L("최근 30일 기록이 불완전하면 휴지통을 비울 수 없어요.", "Incomplete 30-day history blocks emptying Trash."))
                }
            }

            Section {
                // The system disclosure row: its own chevron, keyboard and VoiceOver disclosure trait.
                ForEach(settings.groups) { group in
                    DisclosureGroup(isExpanded: expansion(group.id)) {
                        SettingsScopeGroupSwitch(settings: settings, group: group)
                        ForEach(group.categories) { def in
                            Toggle(isOn: Binding(get: { settings.isEnabled(def.id) },
                                                 set: { settings.setEnabled(def.id, $0) })) {
                                Text(SettingsCatalogText.name(def.id))
                                Text(SettingsCatalogText.detail(for: def))
                            }
                        }
                    } label: {
                        SettingsScopeGroupLabel(settings: settings, group: group)
                    }
                }
            } header: {
                Text(L("스캔 범위", "Scan scope"))
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("끈 카테고리는 점검과 정리에서 찾지 않아요. 다음 스캔부터 적용돼요.", "Disabled categories will be skipped in Checkup and Cleanup starting with your next scan."))
                    Spacer()
                    Button(L("기본값으로", "Reset to Defaults")) { settings.resetScanScope() }
                        .disabled(settings.scanScopeIsDefault)
                }
            }

            Section(L("잡동사니 기준", "Clutter criteria")) {
                Picker(L("큰 파일 기준", "Large file threshold"), selection: $settings.largeFileThresholdMB) {
                    ForEach(SettingsDefaults.choices(SettingsDefaults.largeFileChoicesMB, including: settings.largeFileThresholdMB),
                            id: \.self) { mb in
                        Text(L("\(SettingsDefaults.megabytesText(mb)) 이상", "At least \(SettingsDefaults.megabytesText(mb))")).tag(mb)
                    }
                }
                Picker(L("오래된 파일 기준", "Old file threshold"), selection: $settings.oldFileMonths) {
                    ForEach(SettingsDefaults.choices(SettingsDefaults.oldFileChoicesMonths, including: settings.oldFileMonths),
                            id: \.self) { months in
                        Text(L("\(SettingsDefaults.monthsText(months)) 넘게 열지 않음", "Unopened for over \(SettingsDefaults.monthsText(months))")).tag(months)
                    }
                }
            }

            Section(L("앱 기준", "App criteria")) {
                Picker(L("안 쓰는 앱 기준", "Unused app threshold"), selection: $settings.unusedAppDays) {
                    ForEach(SettingsDefaults.choices(SettingsDefaults.unusedAppChoicesDays, including: settings.unusedAppDays),
                            id: \.self) { days in
                        Text(L("\(SettingsDefaults.monthsText(max(days / 30, 1))) 넘게 열지 않음", "Unopened for over \(SettingsDefaults.monthsText(max(days / 30, 1)))")).tag(days)
                    }
                }
            }

            Section {
                LabeledContent {
                    HStack(spacing: GlintTheme.Space.s) {
                        if checkingAccess {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel(L("확인하는 중", "Checking"))
                        }
                        SettingsAccessStatus(status: model.fullDiskAccess)
                    }
                } label: {
                    Text(L("전체 디스크 접근", "Full Disk Access"))
                    Text(L("휴지통, 메일 첨부 파일, iOS 기기 백업처럼 보호된 폴더를 살펴볼 때 필요해요.", "Required for protected locations like Trash, mail attachments and iOS backups."))
                }
                HStack {
                    Spacer()
                    Button(L("다시 확인", "Check Again")) {
                        checkingAccess = true
                        Task {
                            await model.refreshPermissions()
                            checkingAccess = false
                        }
                    }
                    .disabled(checkingAccess)
                    Button(L("시스템 설정 열기", "Open System Settings")) { Task { await settings.openFullDiskAccessSettings() } }
                }
            } header: {
                Text(L("권한", "Permissions"))
            } footer: {
                Text(L("보호된 경로를 열 수 있는지 확인한 결과예요. 권한을 바꾼 뒤 다시 확인해 주세요. 반영되지 않으면 Glint를 종료하고 다시 여세요. 권한 없이도 다른 위치는 살펴볼 수 있어요.", "This estimate checks access to protected locations. Check again after a permission change. If needed, quit and reopen Glint. Other locations work without this permission."))
            }

            SettingsPrivacySection()
            #if DEBUG
            SettingsSelfRemovalSection(store: model.selfRemoval, isBusy: model.isRunningAnything)
            #endif
        }
        .formStyle(.grouped)
        .task(id: appearsActive) {
            if appearsActive { await model.refreshPermissions() }
        }
        // Expanding a group is view state only; its rows slide in, scoped to that change (the system row animates its
        // chevron itself). Reduce Motion: at once.
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: expandedGroups)
    }

    private func expansion(_ id: String) -> Binding<Bool> {
        Binding(get: { expandedGroups.contains(id) }, set: { open in
            if open { expandedGroups.insert(id) } else { expandedGroups.remove(id) }
        })
    }
}

/// "개발자 캐시 · 12개 중 10개 켜짐": the label of a group's disclosure row. The count rolls as toggles change.
struct SettingsScopeGroupLabel: View {
    let settings: SettingsStore
    let group: SettingsStore.CategoryGroup
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let enabled = settings.enabledCount(in: group.id)
        VStack(alignment: .leading, spacing: 2) {
            Text(SettingsCatalogText.groupName(group.id))
                .foregroundStyle(p.textPrimary)
            Text(L("\(group.categories.count)개 중 \(enabled)개 켜짐", "\(enabled) of \(group.categories.count) enabled"))
                .font(GlintTheme.Typography.captionNumeral)
                .foregroundStyle(p.textSecondary)
                .contentTransition(a.reduceMotion ? .opacity : .numericText())
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// First row inside an expanded group: turns the whole group on or off.
struct SettingsScopeGroupSwitch: View {
    let settings: SettingsStore
    let group: SettingsStore.CategoryGroup

    var body: some View {
        let allOn = settings.enabledCount(in: group.id) == group.categories.count
        HStack {
            Text(L("\(SettingsCatalogText.groupName(group.id)) 전체", "All \(SettingsCatalogText.groupName(group.id))"))
            Spacer()
            Button(allOn ? L("모두 끄기", "Turn All Off") : L("모두 켜기", "Turn All On")) { settings.setEnabled(group: group.id, !allOn) }
                .accessibilityLabel(L("\(SettingsCatalogText.groupName(group.id)) \(allOn ? "모두 끄기" : "모두 켜기")", "\(SettingsCatalogText.groupName(group.id)) \(allOn ? "Turn All Off" : "Turn All On")"))
        }
    }
}

/// Full Disk Access status by shape + words (DESIGN.md §8): granted ✓, not allowed ! (exclamationmark.circle.fill in
/// warning ink, the one shape for a permission Glint is missing; hand.raised.fill means "직접 골라 주세요" only),
/// unknown ?. A re-check that changes it swaps the symbol (replace effect) and cross-fades the word.
struct SettingsAccessStatus: View {
    let status: FullDiskAccessStatus
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let (symbol, text, ink): (String, String, Color) = switch status {
        case .granted: ("checkmark.circle.fill", L("허용됨", "Allowed"), p.accentText)
        case .denied: ("exclamationmark.circle.fill", L("허용 필요", "Permission required"), p.warningText)
        case .unknown: ("questionmark.circle", L("확인 불가", "Undetermined"), p.textSecondary)
        }
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(ink)
                .contentTransition(a.reduceMotion ? .opacity : .symbolEffect(.replace))
            Text(text)
                .foregroundStyle(status == .denied ? p.warningText : p.textPrimary)
                .contentTransition(.opacity)
        }
        .font(GlintTheme.Typography.body.weight(.semibold))
        .animation(.easeOut(duration: GlintTheme.Motion.quick), value: status)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("전체 디스크 접근 \(text)", "Full Disk Access \(text)"))
    }
}

// MARK: - 알림

struct SettingsAlertsTab: View {
    @Bindable var settings: SettingsStore
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @State private var checking = false

    var body: some View {
        let alerts = model.alerts
        Form {
            Section {
                LabeledContent {
                    SettingsNoticePermission(authorization: alerts.authorization)
                } label: {
                    Text(L("알림 허용", "Allow notifications"))
                    Text(SettingsAlertsText.permissionDetail(alerts.authorization))
                }
                switch alerts.authorization {
                case .notDetermined:
                    HStack {
                        Spacer()
                        Button(L("허용 요청", "Request Access")) { Task { await alerts.requestAuthorization() } }
                    }
                case .denied:
                    HStack {
                        Spacer()
                        Button(L("시스템 설정 열기", "Open System Settings")) { Task { await settings.openNotificationSettings() } }
                    }
                case .authorized:
                    EmptyView()
                }
            } header: {
                Text(L("권한", "Permissions"))
            }

            Section(L("디스크 공간", "Disk space")) {
                Toggle(isOn: $settings.lowSpaceAlerts) {
                    Text(L("여유 공간 부족 알림", "Low space alerts"))
                    Text(L("시동 디스크의 여유 공간이 기준보다 적어지면 알려 드려요.", "Get an alert when startup disk free space drops below the threshold."))
                }
                Picker(L("기준", "Threshold"), selection: $settings.lowSpaceThresholdGB) {
                    ForEach(SettingsDefaults.choices(SettingsDefaults.lowSpaceChoicesGB, including: settings.lowSpaceThresholdGB),
                            id: \.self) { gb in
                        Text(L("\(gb) GB 미만", "Below \(gb) GB")).tag(gb)
                    }
                }
                .disabled(!settings.lowSpaceAlerts)
            }
            Section {
                Toggle(isOn: $settings.trashSizeAlerts) {
                    Text(L("휴지통 크기 알림", "Trash size alerts"))
                    Text(L("휴지통이 기준보다 커지면 비울지 물어봐요.", "Get a reminder to empty Trash when it exceeds the threshold."))
                }
                Picker(L("기준", "Threshold"), selection: $settings.trashSizeThresholdGB) {
                    ForEach(SettingsDefaults.choices(SettingsDefaults.trashSizeChoicesGB, including: settings.trashSizeThresholdGB),
                            id: \.self) { gb in
                        Text(L("\(gb) GB 초과", "Above \(gb) GB")).tag(gb)
                    }
                }
                .disabled(!settings.trashSizeAlerts)
                if alerts.trashReading?.outcome == .needsFullDiskAccess {
                    LabeledContent {
                        Button(L("시스템 설정 열기", "Open System Settings")) { Task { await settings.openFullDiskAccessSettings() } }
                    } label: {
                        Label {
                            Text(L("전체 디스크 접근 필요", "Full Disk Access required"))
                            Text(L("휴지통 크기를 읽으려면 전체 디스크 접근을 허용해 주세요. 그 전에는 휴지통 알림을 보내지 않아요.", "Allow Full Disk Access to measure Trash. Trash alerts stay off until then."))
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(p.warningText)
                        }
                    }
                }
            } header: {
                Text(L("휴지통", "Trash"))
            }

            Section {
                LabeledContent(L("지금 값", "Current")) {
                    Text(SettingsAlertsText.currentValues(disk: alerts.diskReading, trash: alerts.trashReading))
                        .font(GlintTheme.Typography.body.monospacedDigit())
                        .contentTransition(.numericText())
                }
                LabeledContent(L("마지막 확인", "Last checked")) {
                    HStack(spacing: GlintTheme.Space.s) {
                        if checking {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel(L("확인하는 중", "Checking"))
                        }
                        Text(alerts.lastCheckedAt.map(SettingsAlertsText.checkedAt) ?? L("아직 확인하지 않았어요", "Not checked yet"))
                            .monospacedDigit()
                    }
                }
                HStack {
                    Spacer()
                    Button(L("지금 확인", "Check Now")) {
                        checking = true
                        Task {
                            await alerts.checkNow()
                            checking = false
                        }
                    }
                    .disabled(checking)
                }
            } header: {
                Text(L("상태", "Status"))
            } footer: {
                Text(L("Glint가 열려 있는 동안 10분마다, 그리고 Glint로 돌아올 때 확인해요. 기준을 넘으면 한 번만 알리고, 기준 아래로 돌아오면 알림을 거둬요. 알림을 누르면 Glint가 해당 화면을 열 뿐, 알림에서는 아무것도 지우지 않아요.", "Glint checks every 10 minutes while open and when you return. Each alert appears once and clears when the reading returns to normal. Clicking opens Glint without removing anything."))
            }
        }
        .formStyle(.grouped)
        .task { await alerts.refresh() }
    }
}

/// Notice permission by shape + words (DESIGN.md §8), like SettingsAccessStatus: allowed ✓, refused !, not asked ?.
struct SettingsNoticePermission: View {
    let authorization: UserNoticeAuthorization
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let (symbol, text, ink): (String, String, Color) = switch authorization {
        case .authorized: ("checkmark.circle.fill", L("허용됨", "Allowed"), p.accentText)
        case .denied: ("exclamationmark.circle.fill", L("허용 안 됨", "Not allowed"), p.warningText)
        case .notDetermined: ("questionmark.circle", L("아직 묻지 않음", "Not requested yet"), p.textSecondary)
        }
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(ink)
                .contentTransition(a.reduceMotion ? .opacity : .symbolEffect(.replace))
            Text(text)
                .foregroundStyle(authorization == .denied ? p.warningText : p.textPrimary)
                .contentTransition(.opacity)
        }
        .font(GlintTheme.Typography.body.weight(.semibold))
        .animation(.easeOut(duration: GlintTheme.Motion.quick), value: authorization)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("알림 \(text)", "Notifications \(text)"))
    }
}

/// 설정 › 알림's words.
enum SettingsAlertsText {
    static func permissionDetail(_ authorization: UserNoticeAuthorization) -> String {
        switch authorization {
        case .authorized: L("기준을 넘으면 알림 센터로 알려 드려요.", "Get a Notification Center alert when a threshold is crossed.")
        case .denied: L("시스템 설정 › 알림 › Glint에서 알림을 허용해 주세요.", "Allow Glint in System Settings › Notifications.")
        case .notDetermined: L("알림을 켜면 macOS가 한 번 물어봐요.", "macOS asks once when you turn on notifications.")
        }
    }

    /// "여유 공간 212.4 GB · 휴지통 1.8 GB": the same numbers the sidebar footer and the menu bar's wells write.
    static func currentValues(disk: AlertsStore.DiskReading?, trash: TrashReading?) -> String {
        let free = disk.map { MenuBarText.bytes($0.free) } ?? "—"
        let bin: String = switch trash?.outcome {
        case .measured(let bytes, _, _)?: MenuBarText.bytes(bytes)
        case .needsFullDiskAccess?: L("권한 필요", "Permission needed")
        case .unreadable?: L("읽지 못함", "Unreadable")
        case nil: "—"
        }
        return L("여유 공간 \(free) · 휴지통 \(bin)", "Free space \(free) · Trash \(bin)")
    }

    /// "오후 2:14 · 방금 전".
    static func checkedAt(_ date: Date) -> String { "\(RecordText.time(date)) · \(RecordText.relative(date))" }
}

// MARK: - 메뉴 막대

/// The switch, and the menu bar window itself as a live preview instead of a description of it (plain content, no
/// glass, so it may sit in the Form). The preview is inert: no sampling loop, no clicks, no shortcuts, no keyboard
/// stops (its buttons are `.focusable(false)` in preview, MenuBarScreen); its numbers are the menu bar window's own
/// (its newest reading, or one reading taken when it has none; the CPU load only as the window measured it), never a
/// made-up sample. VoiceOver reads the footer.
struct SettingsMenuBarTab: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage(PrefKey.showMenuBarExtra.rawValue) private var showMenuBarExtra = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $showMenuBarExtra) {
                    Text(L("메뉴 막대에 표시", "Show in menu bar"))
                    Text(L("화면 위쪽의 폴더 아이콘을 누르면 Mac 상태가 열려요.", "Click the folder in the menu bar to open Mac Status."))
                }
                HStack {
                    Button(MenuBarScreen.openTitle) { openWindow(id: MenuBarScreen.windowID) }
                    Spacer()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
                        Link(L("macOS 메뉴 막대 설정…", "macOS Menu Bar Settings…"), destination: url)
                    }
                }
            } footer: {
                Text(L("폴더 아이콘이 안 보이면 시스템 설정과 Bartender 같은 메뉴 막대 관리 앱에서 Glint가 숨겨져 있는지 확인하세요. Glint의 보기 메뉴에서도 Mac 상태를 열 수 있어요(⇧⌘M).", "If the folder icon is missing, check System Settings and menu bar managers like Bartender for hidden items. You can also open Mac Status from Glint’s View menu (⇧⌘M)."))
            }
            Section {
                MenuBarScreen(preview: true)
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } header: {
                Text(L("메뉴 막대 창 미리 보기", "Preview Menu Bar"))
            } footer: {
                Text(L("Mac 상태 한 줄, 디스크·메모리·배터리·CPU·휴지통·연결된 기기와 네트워크, 오늘의 제안 하나, Glint 열기와 설정이 보여요. Mac 상태 창이 보이는 동안만 2초마다 상태를 다시 읽어요. 메뉴 막대 창에서는 아무것도 지우지 않아요. 정리는 항상 Glint 창에서 확인한 뒤에 해요.", "View your Mac’s status, devices, network and daily tip. Readings refresh every two seconds while the panel is open. Confirm cleanups in the main window. The menu bar never removes files."))
            }
        }
        .formStyle(.grouped)
    }
}
