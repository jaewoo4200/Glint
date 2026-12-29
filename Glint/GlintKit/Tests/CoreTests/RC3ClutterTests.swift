import Foundation
import Testing
@testable import GlintCore

@Suite struct RC3ClutterTests {
    @Test func fullAndFocusedPreserveBoundaries() async throws {
        let h = try DiskScannerTests.Harness()
        for p in ["Documents/a", "Downloads/b", "c", "projects/d", "Documents/x.app/e", "Library/Keychains/f", "Desktop/ignored"] {
            try h.fx.file("home/" + p, bytes: 200_000)
        }
        try h.fx.symlink("home/Documents/link", to: "../projects")
        let rule = IgnoreRule(addedFrom: .clutter, target: .path(h.fx.canonicalRoot + "/home/Desktop/ignored"))
        let scanner = ClutterScanner(policy: h.policy)
        for focus in [false, true] {
            var request = ClutterRequest(duplicateMinimumBytes: 1, ignore: IgnoreMatcher(rules: [rule], loadedAt: .now))
            #expect(!request.focusCommonFolders)
            request.focusCommonFolders = focus
            var groups = [DuplicateGroup]()
            for await event in scanner.scan(request) {
                if case .finished(let result) = event { groups = result.duplicateGroups }
            }
            let group = try #require(groups.first)
            #expect(groups.count == 1)
            let names = Set(group.files.map { URL(filePath: $0).lastPathComponent })
            #expect(names == (focus ? ["a", "b", "c"] : ["a", "b", "c", "d"]))
        }
    }

    @Test func installerEvidenceRecheckedBeforeDisposal() async throws {
        let h = try DisposalEngineTests.Harness()
        let path = "home/Library/Caches/test.dmg"
        try h.fx.file(path)
        var item = try h.admit(path, disposal: .moveToTrash)
        item.origin = .installer(.dmg)
        let engine = DisposalEngine(policy: h.policy, ignoreStore: h.ignore, log: h.log, installerReview: { { _ in false } })
        let plan = await engine.plan([item], module: .applications, settings: .init())
        try #require(plan.items.count == 1)
        var failures = [DisposalFailure]()
        for await event in engine.execute(plan) {
            if case .item(let result) = event, let failure = result.failure { failures.append(failure) }
        }
        #expect(failures == [.refused(.protectedUserData("installerEvidence"))])
        #expect(h.fx.exists(path))
    }
}
