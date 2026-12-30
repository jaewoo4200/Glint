import AppKit
import Combine
import GlintCore
import GlintAutomation
import SwiftUI

/// The main window (research/design/DESIGN.md §2, §10.1, §11): system sidebar (already Liquid Glass) over the
/// Glacier aurora backdrop, the highlighted module's screen in the detail column, and the one floating action bar
/// (ShellActionBar.swift) owned here so its pills morph between screens and modules.
public struct ShellView: View {
    public static let mainWindowID = "main"
    @AppStorage("privacy.sharing") private var sharing = false
    private var shield: Bool {
        guard sharing else { return false }
        if model.showAutomation { return true }
        switch model.selectedModule {
        case .checkup: return model.checkup.phase != .idle && model.checkup.phase != .scanning
        case .clutter: return model.clutter.phase != .scanning && model.clutter.phase != .idle
        case .cleanup: return model.cleanup.phase != .scanning
        default: return true
        }
    }

    @Environment(AppModel.self) private var model
    @SceneStorage("shell.module") private var storedModule = Module.checkup.rawValue
    @Namespace private var barNamespace
    @GlintA11yState private var a
    /// This window's aurora geometry (DESIGN.md §17): the backdrop writes it, panel halos read it. Injected here, so
    /// Settings and the menu bar window (separate scenes) never see it. Sheets inherit it through the environment, but
    /// they draw no halos (each sets `glintHaloEnabled` false), so nothing in a sheet samples this window's sky.
    @State private var sky = GlintSky()
    @State private var historyWarning = false

    public init() {}

    public var body: some View {
        @Bindable var model = model
        @Bindable var updates = model.updates
        NavigationSplitView {
            ShellSidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 300)
        } detail: {
            // The toolbar belongs to the detail column: declared on the split view, macOS 26 drew every trailing item
            // in one glass capsule and ignored the ToolbarSpacer between the module's group and [기록][설정].
            detail
                .toolbar {
                    ShellToolbar(actions: model.showAutomation ? [] : model.shownToolbarActions, showHistory: { model.showHistory = true },
                                 showUtility: model.openUtility, utilityEnabled: model.canOpenUtility)
                }
        }
        .disabled(model.automationBusy && !model.showAutomation)
        .navigationTitle(Text(model.windowTitle))
        .toolbar(removing: .title)
        // No opaque toolbar band over the aurora (DESIGN.md §11); the title stays for the Window menu and VoiceOver.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // The content's minimum, below the 52 pt unified toolbar: the window's own minimum is 900×652. A 548 pt content
        // minimum (a 900×600 window) was tried on 2026-11-03 and broke 점검 and 정리: their screens held the window
        // at about 1180 pt wide, and on 점검's results the action bar covered the 잡동사니 tile's 검토 link. DESIGN.md
        // §10/§11 should say 900×652 until those screens fit 548.
        .frame(minWidth: 900, minHeight: 600)
        // A sheet has no aurora behind it: no halos there. Eyebrows follow 영어 병기 like the window's.
        .sheet(isPresented: $updates.showGuide, onDismiss: {
            updates.finishGuide()
            Task { await updates.check() }
        }) { Welcome(updates: updates) }
        .sheet(isPresented: $model.showHistory) {
            HistoryScreen()
                .environment(model)
                .environment(\.glintHaloEnabled, false)
                .environment(\.glintShowsLatinTails, !GlintLanguage.english && model.settings.showEnglishLabels)
        }
        .sheet(item: $model.utilityPanel, onDismiss: model.utilityDidDismiss) { panel in
            UtilityScreen(panel: panel).environment(model).environment(\.glintHaloEnabled, false)
        }
        .onReceive(NotificationCenter.default.publisher(for: HistoryWriteWarning.notification).receive(on: RunLoop.main)) { _ in
            historyWarning = true
        }
        .alert(L("정리 기록을 저장하지 못했어요", "Couldn’t save cleanup history"), isPresented: $historyWarning) {
            Button(L("확인", "OK"), role: .cancel) {}
        } message: {
            Text(L("기록을 먼저 남기지 못한 작업은 건너뛰었어요. 이미 처리한 항목은 기록에서 빠질 수 있어요. 다시 시도하기 전에 Finder에서 원래 위치와 휴지통을 확인해 주세요.", "Glint skipped actions it could not log in advance. Some completed actions may be missing from History. Check the original location and Trash in Finder before trying again."))
        }
        .environment(sky)
        .modifier(ShellLifecycle(storedModule: $storedModule))
    }

    /// One ZStack so a module switch is a transition, not a cut (DESIGN.md §7); `.id` still resets the screen's own
    /// state. The bar lives outside the switch so its pills morph across modules (§4.4).
    private var detail: some View {
        ZStack {
            if shield {
                ContentUnavailableView {
                    Label(L("화면 공유 모드", "Screen sharing mode"), systemImage: "eye.slash")
                } description: {
                    Text(L("개인 파일 정보가 있는 화면을 가렸습니다.", "This view contains personal file information."))
                } actions: {
                    Button(L("공유 모드 끄기", "Turn off sharing mode")) { sharing = false }
                }
            } else if model.showAutomation && model.mode == .live {
                AutomationDashboard(model: model.automation, inline: true)
                    .padding(.horizontal, 16).padding(.bottom, 16)
            } else {
                ModuleScreen(module: model.selectedModule)
                .id(model.selectedModule)
                .transition(a.reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .offset(y: 8)))
            }
        }
        .animation(.easeOut(duration: GlintTheme.Motion.standard), value: model.selectedModule)
        .overlay(alignment: .bottom) { if !model.showAutomation && !shield { ShellActionBar(namespace: barNamespace) } }
        // The sky drifts only behind the screen whose own scan runs (idle screens stay still, DESIGN.md §7).
        .background {
            GlintBackdrop(intensity: model.backdropIntensity, animated: model.isScanning(model.selectedModule))
                .ignoresSafeArea()
        }
    }
}

/// Module actions first (DESIGN.md §11): screens publish them through `model.setToolbarActions(_:for:)`
/// (ModuleToolbar.swift) because toolbar items declared inside a screen always land after the shell's own. The group is
/// always declared (hidden while empty) so it keeps its place instead of being appended after [기록][설정], and a
/// fixed ToolbarSpacer sets it apart as its own capsule (hidden with it, so an empty slot leaves no gap); the empty
/// principal item keeps both groups at the trailing edge instead of bunched up beside the sidebar (§13). A list screen's
/// `.searchable(placement: .toolbar)` field still comes last: macOS puts the search item of a screen's own modifier
/// after every item declared above it (DefaultToolbarItem(kind: .search) here does not move it).
struct ShellToolbar: ToolbarContent {
    @Environment(\.openWindow) private var openWindow
    @Environment(AppModel.self) private var model
    let actions: [ModuleToolbarAction]
    let showHistory: () -> Void
    let showUtility: (UtilityPanel) -> Void
    let utilityEnabled: Bool

    var body: some ToolbarContent {
        GlintToolbarSplit()
        ToolbarItemGroup(placement: .primaryAction) {
            ForEach(actions) { item in
                Button(action: item.action) { Label(item.title, systemImage: item.symbol) }
                    .help(item.help ?? item.title)
                    .disabled(!item.isEnabled)
            }
        }
        .hidden(actions.isEmpty)
        ToolbarSpacer(.fixed, placement: .primaryAction)
            .hidden(actions.isEmpty)
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                ForEach(UtilityPanel.allCases) { panel in
                    Button { showUtility(panel) } label: { Label(panel.title, systemImage: panel.symbol) }
                }
            } label: { Label(L("도구", "Tools"), systemImage: "square.grid.2x2") }
            .help(L("빠른 검색 (⌘K), Mac 보안 상태, 정리 도우미", "Quick Search (⌘K), Mac security, Cleanup Assistant"))
            .disabled(!utilityEnabled)
            if model.mode == .live {
                Button { openWindow(id: GlintAutomationWindow.id) } label: {
                    Label(L("자동화", "Automation"), systemImage: "bolt.circle")
                }
                .help(L("자동화 · 문서 저장, 유휴 앱 관리, 파일 분류", "Automation · Documents, idle apps and file sorting"))
            }
            Button(action: showHistory) { Label(L("기록", "History"), systemImage: "clock.arrow.circlepath") }
                .help(L("최근 30일 정리 기록과 지난 스캔", "Cleanups from the last 30 days and recent scans"))
            SettingsLink { Label(L("설정", "Settings"), systemImage: "gearshape") }
        }
    }
}

/// Launch, restore, activation, sheet and announcement work of the main window.
private struct ShellLifecycle: ViewModifier {
    @Binding var storedModule: String
    @Environment(AppModel.self) private var model
    @Environment(\.appearsActive) private var appearsActive
    /// The main window, for the sheet watch below.
    @State private var host = HostWindowBox()

    func body(content: Content) -> some View {
        let stage = ShellStageKey(module: model.selectedModule, stage: model.stage(of: model.selectedModule))
        content
            .background(HostWindowReader(box: host))
            .task { await model.start(); await model.updates.check() }
            .onAppear {
                model.restoreSelectionOnce(launch: AppLaunch.launchModule(), stored: Module(stored: storedModule))
                // Capture hook (fake data only): pin light / dark for every scene, whatever the Mac is set to.
                if model.mode == .fake, let appearance = AppLaunch.captureAppearance() { NSApp.appearance = appearance }
            }
            .onDisappear { model.mainWindowHasSheet = false }
            .onChange(of: model.selectedModule) { _, module in storedModule = module.rawValue }
            // Full Disk Access is granted in System Settings: re-probe when the user comes back to the window.
            .onChange(of: appearsActive) { _, active in
                if active { Task { await model.refreshPermissions(); await model.updates.check() } }
            }
            // The screen changes without focus moving: say when a scan or a run ends (DESIGN.md §9 VoiceOver).
            .onChange(of: stage) { old, new in
                announce(from: old, to: new)
                // Results are where a run starts: make sure the ignore list is still readable, so the run pill is
                // locked (disposalLocked) before a plan that DisposalEngine would refuse whole.
                if new.stage == .results, new.module.disposes { Task { await model.ignoreList.load() } }
            }
            // A finished run taps a Force Touch trackpad once (never on streaming updates), unless its screen taps.
            .sensoryFeedback(.levelChange, trigger: stage, condition: ShellStageKey.finishedRun)
            // Every sheet and alert on this window, including the ones a screen keeps in its own state (공간 지도's
            // confirmations): module switches wait for them (AppModel.isShowingSheet).
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)) { note in
                if host.owns(note) { model.mainWindowHasSheet = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
                if host.owns(note) { model.mainWindowHasSheet = false }
            }
            // The window is key again only once its sheet is gone: re-read, so a missed end never blocks the commands.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if host.owns(note) { model.mainWindowHasSheet = host.window?.attachedSheet != nil }
            }
    }

    private func announce(from old: ShellStageKey, to new: ShellStageKey) {
        guard old.module == new.module else { return }
        let badge = model.badge(for: new.module)
        guard let text = AppModel.announcement(module: new.module, from: old.stage, to: new.stage, badge: badge,
                                               scanEnd: model.scanEnd(of: new.module)) else { return }
        AccessibilityNotification.Announcement(text).post()
    }
}

/// The highlighted module and what it is doing: a module switch is not a phase change.
struct ShellStageKey: Equatable {
    var module: Module
    var stage: AppModel.Stage

    /// The highlighted module's run just ended (not a module switch), and its screen does not tap for it itself.
    static func finishedRun(_ old: ShellStageKey, _ new: ShellStageKey) -> Bool {
        guard old.module == new.module, !new.module.tapsOwnRunEnd else { return false }
        return old.stage == .running && new.stage == .done
    }
}

/// Module list with per-module reclaimable badges, and the disk footer that updates the moment a cleanup ends.
struct ShellSidebar: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a

    var body: some View {
        let english = model.settings.showEnglishLabels && !GlintLanguage.english
        let disk = model.diskStatus
        List(selection: Binding<String?>(get: {
            model.showAutomation ? "automation" : model.selectedModule.rawValue
        }, set: { selected in
            guard let selected else { return }
            if selected == "automation" { model.showAutomation = true }
            else if let module = Module(rawValue: selected) { model.select(module) }
        })) {
            ForEach(Module.allCases) { module in
                Label(english ? "\(module.plainTitle) · \(module.eyebrowEnglish)" : module.plainTitle, systemImage: module.symbol)
                    // Tabular digits so the badge does not change width as the review selection moves (DESIGN.md §4.2).
                    .badge(model.badge(for: module).map { Text($0).monospacedDigit() })
                    .tag(module.rawValue)
            }
            if model.mode == .live {
                Divider()
                Label(L("자동화", "Automation"), systemImage: "bolt.circle").tag("automation")
                Button { model.showHistory = true } label: {
                    Label(L("정리 기록", "Cleanup History"), systemImage: "clock.arrow.circlepath")
                }.buttonStyle(.plain).disabled(model.automationBusy)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let release = model.updates.banner {
                ReleaseBanner(release: release, dismiss: model.updates.dismiss)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ZStack {
                switch disk {
                case .ready(let name, let usage):
                    GlintDiskFooter(name: name,
                                    usedGB: Self.gb(usage.used), purgeableGB: Self.gb(usage.purgeable), freeGB: Self.gb(usage.free))
                        .transition(.opacity)
                case .loading:
                    // Same height while the volumes load, so the footer fades in instead of pushing the list up: the
                    // design system's empty track and "—", redacted, since the name is not known yet either.
                    GlintDiskFooter(usedGB: 0, purgeableGB: 0, freeGB: 0, pending: true)
                        .redacted(reason: .placeholder)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(L("디스크 정보를 불러오는 중이에요", "Reading disk usage"))
                        .transition(.opacity)
                case .unavailable(let name):
                    // Read, but no numbers came back: the name and "—", never a skeleton that waits forever.
                    GlintDiskFooter(name: name, usedGB: 0, purgeableGB: 0, freeGB: 0, pending: true)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(L("\(name), 디스크 정보를 읽지 못했어요", "\(name), disk information unavailable"))
                        .transition(.opacity)
                }
            }
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: Self.phase(disk))
        }
    }

    static func gb(_ bytes: ByteCount) -> Double { Double(bytes) / 1_000_000_000 }

    /// Which footer shows (the cross-fade keys on it, not on every number: GlintDiskFooter animates its own).
    private static func phase(_ status: AppModel.DiskStatus) -> Int {
        switch status {
        case .loading: 0
        case .ready: 1
        case .unavailable: 2
        }
    }
}

/// Routes the detail column to the module's screen.
struct ModuleScreen: View {
    let module: Module

    var body: some View {
        switch module {
        case .checkup: CheckupScreen()
        case .cleanup: CleanupScreen()
        case .applications: AppsScreen()
        case .clutter: ClutterScreen()
        case .spaceMap: SpaceMapScreen()
        case .performance: PerformanceScreen()
        }
    }
}
