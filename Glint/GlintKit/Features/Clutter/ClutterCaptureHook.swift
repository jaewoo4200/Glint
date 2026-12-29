#if DEBUG
// GlintFeatures · ClutterCaptureHook: `-GlintClutterCapture <step>` walks the 잡동사니 module to one state on the FAKE
// world so its screens can be captured without Accessibility (a locked Mac exposes no AX windows, so System Events
// cannot press buttons, size windows or type into the search field). Ignored unless the app runs on fake data. Every
// step goes through the same store calls a user's clicks make; the "removing" / "done" steps open the confirm sheet
// through the bar's own request and confirm it for the user.
//
// Steps: idle (nothing) · scanning · hashing (the second stage) · comparing (the third, pictures) · large · old ·
// duplicates · similar · similar-selected (the first group's copies picked) · downloads · downloads-incomplete (the
// 미완료 chip on) · downloads-empty (the 1년 chip, nothing that old) · searchmiss · old-searchmiss · dup-searchmiss ·
// similar-searchmiss · downloads-searchmiss (the search "zzz" on that tab) · dup-locked (the .mov group's copies selected, so its last copy is pinned) ·
// large-selected (the same selection seen from 큰 파일) · confirm · removing · done (Docker.raw, 제주도 드론,
// 사진 백업 2025, ubuntu, Docker.dmg selected; with `-GlintFakeFailures partialDisposalFailure` the second and third
// stay behind, and `-GlintFakePace <ms>` slows the run so its in-between states can be captured).
// The appearance is the shell's (`-GlintCaptureAppearance`). The hook brings the window forward first: an inactive
// window draws flat, untinted glass (a locked Mac cannot activate it; the layout is the same).
import AppKit
import Foundation
import GlintCore

enum ClutterCaptureHook {
    private static var didRun = false

    /// The search a "…searchmiss" step types (matches no file of the fake world).
    static let missQuery = "zzz"
    /// The removal steps' selection, by name (the fake world's standard sample).
    static let removalNames = ["Docker.raw", "제주도 드론", "사진 백업 2025", "ubuntu", "Docker.dmg"]

    static func step(arguments: [String] = CommandLine.arguments) -> String? {
        guard let i = arguments.firstIndex(of: "-GlintClutterCapture"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// Polls `condition` every 50 ms for up to `timeout`; false when it timed out or the hook was cancelled.
    private static func wait(timeout: Duration = .seconds(30), until condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard !Task.isCancelled, clock.now < deadline else { return false }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return true
    }

    /// Runs once per process. Stops as soon as the screen goes away (the task is cancelled), so a module switch never
    /// keeps driving the store.
    static func run(_ step: String, store: ClutterStore) async {
        guard !didRun else { return }
        didRun = true
        // The window has to exist before it can come forward (the first frames of the scene).
        _ = await wait(timeout: .seconds(2)) { NSApp.windows.contains { $0.isVisible && $0.canBecomeMain } }
        NSApp.activate()
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        guard step != "idle", !Task.isCancelled else { return }
        store.startScan()
        switch step {
        case "scanning": return
        case "hashing":
            _ = await wait { store.progress?.phase == .hashing }
            return
        case "comparing":
            _ = await wait { store.progress?.phase == .comparingImages }
            return
        default: break
        }
        await store.awaitTask()
        guard !Task.isCancelled, store.phase == .results else { return }
        if ["confirm", "removing", "done"].contains(step) {
            await remove(step, store: store)
        } else {
            review(step, store: store)
        }
    }

    /// The review steps: a tab, a filter, a search or a selection, as the user's clicks would set them.
    private static func review(_ step: String, store: ClutterStore) {
        switch step {
        case "large": store.tab = .large
        case "old": store.tab = .old
        case "duplicates": store.tab = .duplicates
        case "downloads": store.tab = .downloads
        case "similar": store.tab = .similar
        case "similar-selected":
            if let group = store.similarGroups.first { store.selectSimilarCopies(in: group) }
            store.tab = .similar
        case "downloads-incomplete":
            store.tab = .downloads
            store.incompleteOnly = true
        case "downloads-empty":
            store.tab = .downloads
            store.downloadAge = .year
        case "searchmiss", "old-searchmiss", "dup-searchmiss", "similar-searchmiss", "downloads-searchmiss":
            store.tab = switch step {
            case "old-searchmiss": .old
            case "dup-searchmiss": .duplicates
            case "similar-searchmiss": .similar
            case "downloads-searchmiss": .downloads
            default: .large
            }
            store.searchText = missQuery
        case "dup-locked", "large-selected":
            let movGroup = store.duplicateGroups.first { group in
                group.files.first.flatMap(store.file)?.candidate.name.lowercased().hasSuffix(".mov") == true
            }
            if let movGroup { store.selectDuplicateCopies(in: movGroup) }
            store.tab = step == "dup-locked" ? .duplicates : .large
        default:
            break
        }
    }

    /// The removal steps: the standard selection, the bar's request, and (past "confirm") the sheet's confirm.
    private static func remove(_ step: String, store: ClutterStore) async {
        for name in removalNames {
            // The first pickable match: a download its browser may still be writing never is.
            if let file = store.result?.files.first(where: { $0.candidate.name.contains(name) && store.canSelect($0) }) {
                store.setSelected(file, true)
            }
        }
        store.requestPlan()
        guard step != "confirm" else { return }
        // The sheet is up and has had time to settle before the hook confirms it.
        guard await wait(until: { store.pending != nil }) else { return }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, store.pending != nil else { return }
        store.confirmPending()
    }
}

#endif
