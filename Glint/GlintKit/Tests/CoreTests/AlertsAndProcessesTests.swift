import Foundation
import GlintCore
import Testing

@Suite struct TrashSizerTests {
    @Test func sizesTheTrashContentsOnce() async throws {
        let fx = try Fixture()
        try fx.dir("home")
        try fx.file("home/.Trash/a.pdf", bytes: 40_000, fill: 1)
        try fx.file("home/.Trash/folder/b.mov", bytes: 100_000, fill: 2)
        try fx.file("home/.Trash/folder/c.mov", bytes: 100_000, fill: 3)
        try fx.hardlink("home/.Trash/folder/c-link.mov", to: "home/.Trash/folder/c.mov")
        try fx.file("home/.Trash/.DS_Store", bytes: 6_148)
        try fx.symlink("home/.Trash/link", to: "a.pdf")
        try fx.file("home/Documents/outside.pdf", bytes: 500_000)

        let reading = await TrashSizer(environment: fx.environment()).userTrash()
        guard case .measured(let bytes, let items, let truncated) = reading.outcome else {
            Issue.record("expected a measurement, got \(reading.outcome)")
            return
        }
        #expect(items == 3, "items=\(items)")
        #expect(!truncated)
        #expect(bytes >= 240_000 && bytes < 500_000, "bytes=\(bytes)")
    }

    @Test func missingTrashIsUnreadable() async throws {
        let fx = try Fixture()
        try fx.dir("home")
        let reading = await TrashSizer(environment: fx.environment()).userTrash()
        #expect(reading.outcome == .unreadable(posixCode: ENOENT))
        #expect(reading.bytes == nil)
    }
}

@Suite struct ProcessRulesTests {
    @Test func protectionKeepsSystemAndGlintOutOfReach() {
        let own: BundleID = "com.jaewoolee.Glint"
        #expect(ProcessRules.protection(ownerUID: 501, currentUID: 501, path: "/Applications/Slack.app/Contents/MacOS/Slack",
                                        bundleID: "com.tinyspeck.slackmacgap", ownPID: 10, pid: 20, ownBundleID: own) == nil)
        #expect(ProcessRules.protection(ownerUID: 0, currentUID: 501, path: "/sbin/launchd", bundleID: nil,
                                        ownPID: 10, pid: 1, ownBundleID: own) == .system)
        #expect(ProcessRules.protection(ownerUID: 501, currentUID: 501, path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
                                        bundleID: "com.apple.finder", ownPID: 10, pid: 30, ownBundleID: own) == .system)
        #expect(ProcessRules.protection(ownerUID: 501, currentUID: 501, path: "/usr/libexec/trustd", bundleID: nil,
                                        ownPID: 10, pid: 31, ownBundleID: own) == .system)
        #expect(ProcessRules.protection(ownerUID: 501, currentUID: 501, path: "/Applications/Glint.app/Contents/MacOS/Glint",
                                        bundleID: own, ownPID: 10, pid: 10, ownBundleID: own) == .glint)
        #expect(ProcessRules.protection(ownerUID: 501, currentUID: 501, path: nil, bundleID: own + ".helper",
                                        ownPID: 10, pid: 11, ownBundleID: own) == .glint)
        #expect(ProcessRules.protection(ownerUID: 501, currentUID: 501, path: "/opt/homebrew/bin/node", bundleID: nil,
                                        ownPID: 10, pid: 40, ownBundleID: own) == nil)
    }

    @Test func cpuCoresIsTheDeltaOverTheInterval() {
        let first = ProcessRules.Reading(pid: 7, cpuNanoseconds: 2_000_000_000, memoryBytes: 1, ownerUID: 501)
        let second = ProcessRules.Reading(pid: 7, cpuNanoseconds: 5_000_000_000, memoryBytes: 1, ownerUID: 501)
        #expect(ProcessRules.cpuCores(first: first, second: second, interval: .seconds(2)) == 1.5)
        #expect(ProcessRules.cpuCores(first: nil, second: second, interval: .seconds(2)) == 0)
        #expect(ProcessRules.cpuCores(first: second, second: first, interval: .seconds(2)) == 0)
        #expect(ProcessRules.cpuCores(first: first, second: second, interval: .zero) == 0)
        let other = ProcessRules.Reading(pid: 8, cpuNanoseconds: 9_000_000_000, memoryBytes: 1, ownerUID: 501)
        #expect(ProcessRules.cpuCores(first: other, second: second, interval: .seconds(2)) == 0)
    }

    @Test func sortedPutsTheBusiestFirst() {
        let a = ProcessLoad(pid: 3, name: "a", cpuCores: 0.5, memoryBytes: 10, ownerUID: 501)
        let b = ProcessLoad(pid: 2, name: "b", cpuCores: 0.5, memoryBytes: 20, ownerUID: 501)
        let c = ProcessLoad(pid: 1, name: "c", cpuCores: 2.0, memoryBytes: 1, ownerUID: 501)
        let d = ProcessLoad(pid: 0, name: "d", cpuCores: 0.5, memoryBytes: 20, ownerUID: 501)
        #expect(ProcessRules.sorted([a, b, c, d]).map(\.pid) == [1, 0, 2, 3])
        let scan = ProcessScan(processes: [a, b, c, d], interval: .seconds(2), coreCount: 10, sampledAt: Date())
        #expect(scan.heavy(minimumCPU: 1, minimumMemory: 15).map(\.pid) == [0, 2, 1].sorted(by: { lhs, rhs in
            scan.processes.firstIndex { $0.pid == lhs }! < scan.processes.firstIndex { $0.pid == rhs }!
        }))
    }
}

@Suite struct ClutterDownloadsTests {
    @Test func downloadsRootListsTopLevelItemsAsUnits() async throws {
        let fx = try Fixture()
        try fx.dir("home")
        try fx.file("home/Downloads/Docker.dmg", bytes: 300_000, fill: 1)
        try fx.file("home/Downloads/unzipped/one.txt", bytes: 50_000, fill: 2)
        try fx.file("home/Downloads/unzipped/two.txt", bytes: 50_000, fill: 3)
        try fx.file("home/Downloads/Installer.app/Contents/MacOS/Installer", bytes: 80_000, fill: 4)
        try fx.file("home/Downloads/.DS_Store", bytes: 6_148)
        try fx.symlink("home/Downloads/alias", to: "Docker.dmg")
        try fx.file("home/Documents/elsewhere.pdf", bytes: 300_000, fill: 5)

        let policy = SafetyPolicy(environment: fx.environment())
        let request = ClutterRequest(roots: [.clutter(.downloads)], largeThreshold: 200_000, findDuplicates: false, ignore: .empty())
        var result: ClutterResult?
        for await event in ClutterScanner(policy: policy).scan(request) {
            if case .finished(let r) = event { result = r }
        }
        let r = try #require(result)
        let byName = Dictionary(uniqueKeysWithValues: r.files.map { ($0.candidate.name, $0) })
        #expect(Set(byName.keys) == ["Docker.dmg", "unzipped", "Installer.app"])
        #expect(byName["Docker.dmg"]?.kinds == [.download])
        #expect(byName["unzipped"]?.candidate.allocatedBytes ?? 0 >= 100_000)
        #expect(byName["Installer.app"]?.candidate.allocatedBytes ?? 0 >= 80_000)
        #expect(byName["Docker.dmg"]?.addedAt != nil)
        #expect(r.downloadBytes == r.files.reduce(0) { $0 + $1.candidate.allocatedBytes })
        #expect(r.files.first?.candidate.name == "Docker.dmg")
        #expect(r.foundCount == 0 && r.isClean)   // a Downloads-only scan lists rows but finds nothing
    }

    @Test func homeAndDownloadsRootsMergeTheSameFile() async throws {
        let fx = try Fixture()
        try fx.dir("home")
        try fx.file("home/Downloads/big.iso", bytes: 300_000, fill: 1)
        let policy = SafetyPolicy(environment: fx.environment())
        let request = ClutterRequest(roots: [.clutter(.home), .clutter(.downloads)], largeThreshold: 200_000,
                                     findDuplicates: false, ignore: .empty())
        var result: ClutterResult?
        for await event in ClutterScanner(policy: policy).scan(request) {
            if case .finished(let r) = event { result = r }
        }
        let r = try #require(result)
        #expect(r.files.count == 1)
        #expect(r.files.first?.kinds == [.large, .download])
        #expect(r.files.first?.addedAt != nil)
        #expect(r.foundCount == 1 && !r.isClean)
    }
}
