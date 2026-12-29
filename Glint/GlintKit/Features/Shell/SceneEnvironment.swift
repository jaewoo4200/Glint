// GlintFeatures · SceneEnvironment: what every Glint scene (main window, Settings, the menu bar window) gets from the
// app, the menu bar preference that decides whether the status item exists, and the module commands.
import Foundation
import GlintCore
import Observation
import SwiftUI

extension View {
    /// The Glint environment of one scene: the shared model, the "영어 병기" preference for eyebrows (DESIGN.md §5,
    /// §17.7 `glintShowsLatinTails`), whether panels draw their colour halo (only the main window has an aurora behind
    /// them: Settings and the menu bar window pass `halos: false`), and the fake-data capture overrides.
    public func glintScene(_ model: AppModel, halos: Bool = true) -> some View {
        modifier(GlintSceneEnvironment(model: model, halos: halos))
    }
}

private struct GlintSceneEnvironment: ViewModifier {
    let model: AppModel
    let halos: Bool
    @AppStorage(PrefKey.look.rawValue) private var rawLook = GlintLook.glass.rawValue
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let look = GlintLook.selected(rawLook)
        let palette = look.palette(dark: scheme == .dark, contrast: contrast == .increased)
        content
            .environment(\.glintLook, look)
            .environment(\.glintPalette, palette)
            .environment(\.glintShowsLatinTails, !GlintLanguage.english && model.settings.showEnglishLabels)
            .environment(\.glintHaloEnabled, halos)
            .modifier(GlintLaunchOverrides(enabled: model.mode == .fake))
            .environment(model)
            .environment(\.locale, GlintLanguage.locale)
    }
}

/// `-GlintForce…` / `-GlintPreviewFocus` (AppLaunch): applied with fake data only, so the shipping app never forces
/// an accessibility branch.
private struct GlintLaunchOverrides: ViewModifier {
    let enabled: Bool
    private static let forcing = AppLaunch.forcing()
    private static let focus = AppLaunch.previewFocus()

    func body(content: Content) -> some View {
        if enabled, Self.forcing != GlintAccessibility() || Self.focus != nil {
            content
                .glintTheme(forcing: Self.forcing)
                .environment(\.glintPreviewFocus, Self.focus)
        } else {
            content
        }
    }
}

/// Whether the menu bar extra is inserted (PrefKey.showMenuBarExtra), owned by the app so it follows the Settings
/// switch even while the main window is closed. A plain observable value mirrored from UserDefaults through its change
/// notification: binding `MenuBarExtra(isInserted:)` to @AppStorage made SwiftUI rebuild the main menu in a loop
/// (100 % CPU). ⌘-dragging the status item off the menu bar flips `isInserted`, which is written back.
@Observable
public final class MenuBarPreference {
    public var isInserted: Bool {
        didSet {
            if defaults.bool(forKey: Self.key) != isInserted { defaults.set(isInserted, forKey: Self.key) }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observer: GlintNotificationToken?
    private static let key = PrefKey.showMenuBarExtra.rawValue

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isInserted = defaults.bool(forKey: Self.key)
        let token = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                           queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        observer = GlintNotificationToken(token)
    }

    /// Re-reads the preference (another scene wrote it). Assigns only on a real change, so the scene graph is not
    /// invalidated by unrelated defaults writes (the status item writes its own autosave keys).
    func sync() {
        let wanted = defaults.bool(forKey: Self.key)
        if wanted != isInserted { isInserted = wanted }
    }
}

/// Removes a block observer when its owner goes away.
private nonisolated final class GlintNotificationToken: @unchecked Sendable {
    private let raw: any NSObjectProtocol
    init(_ raw: any NSObjectProtocol) { self.raw = raw }
    deinit { NotificationCenter.default.removeObserver(raw) }
}

/// View › 점검 … 성능 with ⌘1–⌘6 (after the sidebar commands): switches the highlighted module and brings the main
/// window forward (the shortcut also works from Settings). Disabled while a sheet is up on the main window (기록, a
/// module's confirmation, a screen's own alert): the module must not change behind it. The action checks again, in case
/// the menu has not caught up with the sheet yet.
///
/// Then 스캔 with ⌘R (DESIGN.md §10.2: Return is the hero's, ⌘R the menu's): the highlighted module's own scan control
/// as it stands (`AppModel.scanCommand`): the hero on idle and done screens, the toolbar's 다시 스캔 / 다시 계산 on
/// results. Disabled while that module scans or runs, while another module's work blocks it (점검 waits for every scan
/// and run, 정리 and 잡동사니 for the checkup: `AppModel.scanBlocked`), behind a sheet, and where the screen offers no
/// rescan.
public struct GlintModuleCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) { self.model = model }

    public var body: some Commands {
        let blocked = model.isShowingSheet
        let canScan = model.canScan
        CommandGroup(after: .sidebar) {
            Divider()
            Button(L("빠른 검색…", "Quick Search…")) {
                openWindow(id: ShellView.mainWindowID)
                model.openUtility(.search)
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(!model.canOpenUtility)
            Button(MenuBarScreen.openTitle) { openWindow(id: MenuBarScreen.windowID) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            ForEach(Array(Module.allCases.enumerated()), id: \.element) { index, module in
                Button(module.plainTitle) {
                    guard !model.isShowingSheet else { return }
                    model.select(module)
                    openWindow(id: ShellView.mainWindowID)
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .disabled(blocked)
            }
            Divider()
            Button(L("스캔", "Scan")) {
                // Read again at the press: the screen may have moved on since the menu was drawn.
                guard let scan = model.scanCommand else { return }
                openWindow(id: ShellView.mainWindowID)
                scan()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!canScan)
        }
    }
}
