import GlintCore
import GlintFeatures
import SwiftUI

/// Glint's main window, optional automation window, settings, and opt-in menu bar extra.
/// The automation panel has its own environment. Only the main window draws the aurora.
@main
struct GlintApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Owned by the delegate, which waits for a running cleanup before the app quits.
    private var model: AppModel { appDelegate.model }
    /// Whether the status item exists. A plain observable value that follows PrefKey.showMenuBarExtra through
    /// UserDefaults' change notification, owned here so the Settings switch works while the main window is closed.
    /// An @AppStorage binding straight into `MenuBarExtra(isInserted:)` made SwiftUI rebuild the main menu in a loop
    /// (100% CPU, accessibility requests failing).
    @State private var menuBar = MenuBarPreference()

    var body: some Scene {
        Window("Glint", id: ShellView.mainWindowID) {
            ShellView()
                .glintScene(model)
                .modifier(NoticeWindowOpener(model: model))
        }
        .defaultSize(width: 1200, height: 760)
        .windowResizability(.contentMinSize)
        .commands {
            SidebarCommands()
            GlintModuleCommands(model: model)
        }

        Window("Glint · 자동화", id: GlintAutomationWindow.id) {
            GlintAutomationWindow(model: model)
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 1050, height: 728)
        .windowResizability(.contentMinSize)

        Window(MenuBarScreen.windowTitle, id: MenuBarScreen.windowID) {
            MenuBarScreen()
                .fixedSize()
                .glintScene(model, halos: false)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)

        Settings {
            SettingsScreen()
                .glintScene(model, halos: false)
        }

        // A folder and checkmark at menu-bar scale. Name it explicitly for VoiceOver.
        MenuBarExtra(isInserted: $menuBar.isInserted) {
            MenuBarScreen(menuBar: menuBar)
                .glintScene(model, halos: false)
        } label: {
            Image("MenuBarIcon")
                .renderingMode(.template)
                .accessibilityLabel("Glint")
                .modifier(NoticeWindowOpener(model: model))
        }
        .menuBarExtraStyle(.window)
    }
}

/// A tapped notice (AppModel.mainWindowRequest) brings the main window forward, opening it if it was closed. Hosted by
/// the main window and by the status item's label, which stays alive while the window is closed (with neither,
/// Glint has quit, and a tapped notice launches it with the window open).
private struct NoticeWindowOpener: ViewModifier {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onChange(of: model.mainWindowRequest) {
            openWindow(id: ShellView.mainWindowID)
            NSApplication.shared.activate()
        }
    }
}
