#if DEBUG
// GlintFeatures · AppsCaptureHook: `-GlintAppsCapture <step>` walks the 앱 module to one state on the FAKE world so
// its screens can be captured without Accessibility (a locked Mac exposes no AX windows, so System Events cannot
// press buttons). Ignored unless the app runs on fake data. Every step goes through the same store calls and the
// same confirmation sheet a user would; the "removing" / "done" steps press the sheet's confirm for the user.
//
// Steps: idle (nothing) · scanning · browse · resources · leftovers · installers · confirm · removing · done
// (with `-GlintFakeFailures appWillNotQuit`, removing / done show the skipped app and its force-quit retry).
// `-GlintCaptureAppearance dark|light` pins the appearance (the Mac switches Light/Dark on its own schedule). The hook
// brings the window forward first: an inactive window draws flat, untinted glass, so v2 depth could not be judged.
import AppKit
import Foundation
import GlintCore

enum AppsCaptureHook {
    private static var didRun = false

    static func step(arguments: [String] = CommandLine.arguments) -> String? {
        guard let i = arguments.firstIndex(of: "-GlintAppsCapture"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// `-GlintCaptureAppearance dark|light`: fake world captures only (the caller checks the mode).
    static func applyAppearance(arguments: [String] = CommandLine.arguments) {
        guard let i = arguments.firstIndex(of: "-GlintCaptureAppearance"), i + 1 < arguments.count else { return }
        switch arguments[i + 1].lowercased() {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
    }

    /// Activates the app and its main window, so the capture shows the active-window glass (tint, rims, depth).
    private static func activateWindow() {
        NSApp.activate()
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }

    /// Polls `condition` every 50 ms for up to `timeout`; false when it timed out or the hook was cancelled.
    private static func wait(timeout: Duration = .seconds(10), until condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard !Task.isCancelled, clock.now < deadline else { return false }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return true
    }

    /// Runs once per process. `present` shows a plan in the sheet; `confirm` runs what the sheet shows. Stops as soon
    /// as the screen goes away (the task is cancelled), so a module switch never keeps driving the store.
    static func run(_ step: String, store: ApplicationsStore, present: @escaping (AppsPendingPlan) -> Void,
                    confirm: @escaping (AppsPendingPlan) -> Void) async {
        guard !didRun else { return }
        didRun = true
        applyAppearance()
        // The window has to exist before it can come forward (the first frames of the scene).
        _ = await wait(timeout: .seconds(2)) { NSApp.windows.contains { $0.isVisible && $0.canBecomeMain } }
        activateWindow()
        guard step != "idle", !Task.isCancelled else { return }
        store.scan()
        guard step != "scanning" else { return }
        await store.awaitTask()
        guard !Task.isCancelled, store.phase == .browsing else { return }
        func app(_ id: String) -> InstalledApp? { store.apps.first { $0.bundleID == id } }
        switch step {
        case "resources":
            if let slack = app("com.tinyspeck.slackmacgap") {
                store.toggle(slack)
                store.highlight(slack)
                _ = await wait { !store.resourceList(for: slack.id).isEmpty && !store.loadingResources.contains(slack.id) }
            }
        case "leftovers":
            store.group = .leftovers   // the store highlights the first group
        case "installers":
            store.group = .installers
            for name in ["Slack-4.46.101-macOS.dmg", "googlechrome.dmg"] {
                if let file = store.installers.first(where: { $0.url.lastPathComponent == name }) { store.toggle(file) }
            }
        case "confirm", "removing", "done":
            for id in ["com.tinyspeck.slackmacgap", "com.kakao.kakaotalkmac", "com.docker.docker"] {
                if let a = app(id) { store.toggle(a) }
            }
            if let slack = app("com.tinyspeck.slackmacgap") { store.highlight(slack) }
            let pending = AppsPendingPlan(kind: .uninstall(await store.planUninstall(), forceQuit: false))
            guard !Task.isCancelled else { return }
            present(pending)
            guard step != "confirm" else { return }
            // The sheet is up (the store holds it) and has had time to settle before the hook confirms it.
            guard await wait(until: { store.pending != nil }) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, store.pending != nil else { return }
            confirm(pending)
            if step == "done" { _ = await wait(timeout: .seconds(30)) { store.phase == .done } }
        default:
            break
        }
    }
}

#endif
