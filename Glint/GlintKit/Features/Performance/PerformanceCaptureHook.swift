#if DEBUG
// GlintFeatures · PerformanceCaptureHook: `-GlintPerformanceCapture <step>` walks the 성능 module to one state on the
// FAKE world so its screens can be captured without Accessibility (a locked Mac exposes no AX windows, so System
// Events cannot press buttons). Ignored unless the app runs on fake data. Every step goes through the same store
// calls and the same confirmation sheet a user would; the "running" / "done" steps press the sheet's confirm.
//
// Steps: idle (nothing) · scanning · results · confirm · running · done · emptyplan.
// emptyplan opens the sheet the engine's backstop gives a row the ignore list covers (as when a rule is added after
// the scan; the review itself locks such a row): one refused row and 닫기.
// results checks the user launch agents that can be checked (the first set to 제거; Spotify's agent is on the ignore
// list, so it is locked with its badge), the classic
// "Figma" row and the oldest snapshot, and highlights the 제거 agent; among the heavy processes it checks the busiest app
// and the busiest helper (the sheet then shows "앱 종료 1개 · 헬퍼 1개" and the force-quit box, the done screen the quit
// app and the helper's termination request). With `-GlintFakeFailures appWillNotQuit` the app's quit times out and the
// done screen shows its "응답 없음" row. With `-GlintFakeFailures toolFails` the scan
// reads launchd as unknown (every agent then offers 제거 only) and the snapshot list fails, so the run is the first
// agent's plist + Figma, and the classic unregister fails.
// `-GlintCaptureAppearance dark|light` pins the app's appearance for the capture (the Mac switches Light/Dark on its
// own schedule, and `-AppleInterfaceStyle` launch arguments are ignored). The hook brings the window forward first: an
// inactive window draws flat, untinted glass, and the scan ring's comet and the backdrop's drift run only while the
// window is active. It stops as soon as the screen goes away (its task is cancelled), so a module switch never keeps
// driving the store, and never presents or confirms a plan behind another module.
import AppKit
import Foundation
import GlintCore

enum PerformanceCaptureHook {
    private static var didRun = false

    static func step(arguments: [String] = CommandLine.arguments) -> String? {
        guard let i = arguments.firstIndex(of: "-GlintPerformanceCapture"), i + 1 < arguments.count else { return nil }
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

    /// Sleeps for `duration`; false when the hook was cancelled meanwhile (a cancelled sleep throws at once, and the
    /// step after it must not run).
    private static func pause(_ duration: Duration) async -> Bool {
        do { try await Task.sleep(for: duration) } catch { return false }
        return !Task.isCancelled
    }

    /// Runs once per process. `present` shows a plan in the sheet; `confirm` runs what the sheet shows. Every await is
    /// followed by a cancellation check: the screen's task is cancelled when it goes away.
    static func run(_ step: String, store: PerformanceStore, present: @escaping (PerformanceStore.Plan) -> Void,
                    confirm: @escaping (PerformanceStore.Plan) -> Void) async {
        guard !didRun, step != "idle" else { return }
        didRun = true
        // The window has to exist before it can come forward (the first frames of the scene).
        _ = await wait(timeout: .seconds(2)) { NSApp.windows.contains { $0.isVisible && $0.canBecomeMain } }
        activateWindow()
        guard await pause(.milliseconds(600)) else { return }
        store.startScan()
        guard step != "scanning" else { return }
        await store.awaitTask()
        guard !Task.isCancelled, store.phase == .results else { return }

        if step == "emptyplan" {
            guard let ignored = store.items.first(where: store.isIgnored),
                  let action = PerformanceStore.defaultAction(for: ignored) else { return }
            let plan = await store.plan(for: PerformanceStore.Selection(snapshots: [], chosen: [ignored.id: action]))
            guard !Task.isCancelled, store.phase == .results else { return }
            present(plan)
            return
        }

        // The first agent is set to 제거, any second one keeps its default action (끄기 when loaded).
        let agents = store.items(of: .userLaunchAgent).filter { store.canSelect($0) }
        if let first = agents.first {
            store.toggle(first)
            store.setAction(first, .remove)
        }
        if agents.count > 1 { store.toggle(agents[1]) }
        if let figma = store.items(of: .classicLoginItem).first(where: { $0.name == "Figma" }) { store.toggle(figma) }
        if let snapshot = store.snapshots.first { store.toggle(snapshot) }
        // The whole tasks that can run (with `-GlintFakeHelper enabled`: DNS and purgeable space), and the system
        // daemon the helper can switch off.
        for id in [MaintenanceTaskID.purgeableSpace, .flushDNSCache] { store.toggle(id) }
        if let daemon = store.items(of: .localLaunchDaemon).first(where: { store.canSelect($0) }) { store.toggle(daemon) }
        let quittable = store.processes.filter { store.canSelect($0) }
        if let app = quittable.first(where: \.isApp) { store.toggle(app) }
        if let helper = quittable.first(where: { !$0.isApp }) { store.toggle(helper) }
        if let highlighted = agents.first { store.highlight(highlighted) }
        guard step != "results" else { return }

        let plan = await store.plan()
        guard !Task.isCancelled, store.phase == .results else { return }
        present(plan)
        guard step != "confirm" else { return }
        // The sheet is up (the store holds it) and has had time to settle before the hook confirms it.
        guard await wait(until: { store.pending != nil }), await pause(.seconds(1.5)), store.pending != nil else { return }
        confirm(plan)
    }
}

#endif
