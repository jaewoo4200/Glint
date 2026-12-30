import Foundation
import Testing
@testable import GlintCore

@Suite struct RC5Tests {
    @Test(arguments: ["deleted", "changed", "replaced", "noSurvivor", "similar", "untouched", "nested"])
    func preserveOtherCopy(_ scenario: String) async throws {
        let fx = try Fixture()
        let original = try fx.file("home/Documents/a.bin", bytes: 2048)
        let copy = try fx.file("home/Documents/b.bin", bytes: 2048)
        let policy = SafetyPolicy(environment: fx.environment())
        var snapshot: ClutterResult?
        for await event in ClutterScanner(policy: policy).scan(.init(roots: [.clutter(.home)], largeThreshold: 1,
                                                                        duplicateMinimumBytes: 1, ignore: .empty())) {
            if case .finished(let r) = event { snapshot = r }
        }
        var result = try #require(snapshot)
        let group = try #require(result.duplicateGroups.first)
        if scenario == "similar" {
            result.similarGroups = [.init(id: 0, files: group.files, maxDistance: 1, dimensionsByFile: [:])]
            result.duplicateGroups = []
        }
        let engine = DisposalEngine(policy: policy, ignoreStore: InMemoryIgnoreStore(),
                                    log: JSONLDeletionLog(directory: fx.root.appending(path: "logs")),
                                    trash: { _, _ in .failure(.trashFailed(code: 999)) })
        let target = try #require(result.files.first { $0.candidate.name == "b.bin" })
        var selected = [target.candidate]
        if scenario == "noSurvivor" { selected = result.files.map(\.candidate) }
        if scenario == "nested" {
            var directory = target.candidate
            directory.relativeComponents.removeLast()
            directory.id = directory.path
            selected = [directory]
        }
        var plan = await engine.plan(selected, module: .clutter, settings: DisposalSettings(alwaysTrash: true))
        plan.protectCopies(in: result)
        if scenario == "noSurvivor" || scenario == "nested" {
            #expect(plan.items.isEmpty && !plan.refused.isEmpty)
            return
        }
        let proof = try #require(plan.items.first?.retainedCopies?.first)
        #expect(proof.valid(policy: policy, ignore: .empty(), cache: DigestMemo()))
        if scenario == "untouched" { return }
        if scenario == "replaced" { try Data(repeating: 65, count: 2048).write(to: original, options: .atomic) }
        else if scenario == "changed" { try Data(repeating: 66, count: 2048).write(to: original) }
        else { try FileManager.default.removeItem(at: original) }
        var skipped = false
        for await event in engine.execute(plan) {
            if case .item(let r) = event, case .refused(.changed("retainedCopy"))? = r.failure {
                skipped = r.outcome == .skipped
            }
        }
        #expect(skipped)
        #expect(try Data(contentsOf: copy).count == 2048)
    }

    @Test func diskMemoRequiresFreshIdentityAndContainsNoPaths() async throws {
        let fx = try Fixture()
        let original = try fx.file("home/Documents/PRIVATE_TEST_NAME.bin", bytes: 4096)
        try fx.file("home/Documents/copy.bin", bytes: 4096)
        let location = fx.root.appending(path: "cache.json")
        func scan() async -> (Int, Int) {
            let scanner = ClutterScanner(policy: SafetyPolicy(environment: fx.environment()), cacheURL: location)
            let session = ClutterSession()
            var request = ClutterRequest(roots: [.clutter(.home)], largeThreshold: 1, duplicateMinimumBytes: 1, ignore: .empty())
            request.session = session
            var groups = -1
            for await event in scanner.scan(request) {
                if case .finished(let result) = event { groups = result.duplicateGroups.count }
            }
            return (groups, session.reused)
        }
        let first = await scan()
        #expect(first.0 == 1 && first.1 == 0)
        let text = try String(contentsOf: location, encoding: .utf8)
        #expect(!text.contains("PRIVATE_TEST_NAME") && !text.contains("Documents"))
        let warm = await scan()
        #expect(warm.0 == 1 && warm.1 == 2)
        try Data(repeating: 99, count: 4096).write(to: original, options: .atomic)
        let updated = await scan()
        #expect(updated.0 == 0 && updated.1 == 1)
        try Data("bad cache".utf8).write(to: location)
        let corrupt = await scan()
        #expect(corrupt.0 == 0 && corrupt.1 == 0)
    }
}
