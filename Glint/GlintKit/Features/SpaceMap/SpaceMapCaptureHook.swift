#if DEBUG
// GlintFeatures · SpaceMapCaptureHook: `-GlintSpaceMapCapture <step>` walks the 공간 지도 module to one state on the
// FAKE world so its screens can be captured without Accessibility (a locked Mac exposes no AX windows, so System
// Events cannot press buttons). Ignored unless the app runs on fake data. Every step goes through the same store
// calls a user would; "removing" / "done" confirm the review sheet for the user.
//
// Steps: idle (nothing) · scanning · map (the volume's top level) · folder (Users › jaewoo › Downloads, two files
// selected, the zip in the inspector) · deep (inside the selected Downloads › 강의 자료: every row covered by its
// folder) · review (the sheet for that selection) · removing · done.
// Pair with `-GlintFakePace 400` to hold scanning / removing on screen.
import Foundation
import GlintCore

enum SpaceMapCaptureHook {
    private static var didRun = false

    static func step(arguments: [String] = CommandLine.arguments) -> String? {
        guard let i = arguments.firstIndex(of: "-GlintSpaceMapCapture"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    /// Runs once per process.
    static func run(_ step: String, store: SpaceMapStore) async {
        guard !didRun, step != "idle" else { return }
        didRun = true
        try? await Task.sleep(for: .milliseconds(600))
        if store.targets.isEmpty { await store.refreshTargets() }
        store.startScan()
        guard step != "scanning" else { return }
        await store.awaitTask()
        guard step != "map" else { return }

        for name in ["Users", "jaewoo", "Downloads"] {
            guard let row = store.currentRows.first(where: { $0.name == name }) else { return }
            await store.openAndWait(row)
        }
        if step == "deep" {
            guard let lecture = store.currentRows.first(where: { $0.name == "강의 자료" }) else { return }
            store.setSelected(lecture, true)
            await store.openAndWait(lecture)
            return
        }
        for name in ["사진 백업 2025.zip", "Docker.dmg"] {
            if let row = store.currentRows.first(where: { $0.name == name }) { store.setSelected(row, true) }
        }
        if let zip = store.currentRows.first(where: { $0.name == "사진 백업 2025.zip" }) { store.hover(zip.id, from: .map) }
        guard step != "folder" else { return }

        await store.prepareReview()
        guard step != "review" else { return }
        try? await Task.sleep(for: .seconds(1.5))
        // The confirm button's path: the sheet closes with its plan and its onDismiss starts the move
        // (SpaceMapScreen). Started here only if the sheet never reports its dismissal.
        store.acceptReview()
        for _ in 0..<40 where store.acceptedReview != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        store.startAcceptedReview()
        guard step != "removing" else { return }
        await store.awaitTask()
    }
}

#endif
