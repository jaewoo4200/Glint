import AppKit
import GlintCore
import GlintFeatures

/// The few app-level behaviours SwiftUI scenes do not cover. Owns the app's one model, so quitting can wait for a run.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Every scene's model (GlintApp reads it from here).
    let model = AppModel()
    private var quitPending = false

    /// Before any scene or AppModel.start(): the notification delegate must be set while launching, or the tap that
    /// launched Glint is reported to nobody. The tap is then held until the alerts store subscribes.
    func applicationWillFinishLaunching(_ notification: Notification) {
        model.services.notices.install()
    }

    /// Closing the main window quits Glint unless the menu bar extra is shown (the quit still waits for a run, below).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: PrefKey.showMenuBarExtra.rawValue)
    }

    /// ⌘Q, the menu bar's Glint 종료 and the last window closing all end here. A run that is moving files cannot stop
    /// half way (its bar says "시작한 정리는 끝까지 진행해요" and 중지 is off), so Glint quits once it has finished,
    /// never in the middle of a batch.
    ///
    /// Glint 제거 (RemovalQuitFlag set): the run has finished and moved the saved window state and the preferences to
    /// the Trash, so quit at once, with every window, including any opened since the run's own pass, non-restorable so
    /// AppKit has nothing to write back to Saved Application State at quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if RemovalQuitFlag.shared.isSet {
            SelfRemovalQuit.disableWindowRestoration()
            return .terminateNow
        }
        guard model.isRunningAnything else { return .terminateNow }
        guard !quitPending else { return .terminateLater }
        quitPending = true
        Task {
            await model.waitForRuns()
            quitPending = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
