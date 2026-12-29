import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Failure injection")
struct FailureInjectionTests {
    @Test("no Full Disk Access: permissions, junk access, disk map gating")
    func fullDiskAccessDenied() async throws {
        let world = FakeWorld(failures: .fullDiskAccessDenied)
        await Fixture.registerVolumes(world)
        let permissions = FakePermissions(world: world)
        #expect(await permissions.fullDiskAccess() == .denied)
        #expect(await permissions.access(to: Fixture.url("~/.Trash")) == .tccDenied)
        #expect(await permissions.access(to: Fixture.url("~/Library/Mail")) == .tccDenied)
        #expect(await permissions.access(to: Fixture.url("~/Downloads")) == .readable)
        #expect(await permissions.access(to: Fixture.url("~/Nowhere")) == .absent)

        let result = Fixture.junk(world)
        for id in ["userTrash", "mailDownloads", "iosBackups", "volumeTrash"] {
            let category = try Fixture.category(result, id)
            #expect(category.access == .tccDenied && category.items.isEmpty, "\(id)")
        }
        let caches = try Fixture.category(result, "userCaches")
        #expect(caches.access == .readable && !caches.items.isEmpty)
        #expect(!caches.items.contains { $0.candidate.path.contains("/Library/Containers/") })

        let tree = Fixture.tree(world)   // the request says granted; the world says otherwise
        let containers = try #require(Fixture.node(tree, "~/Library/Containers"))
        #expect(tree.nodes[Int(containers)].extra.contains(.needsFullDiskAccess))
    }

    @Test("unreadable junk roots: every category posixDenied, the scan still finishes")
    func junkRootsUnreadable() async throws {
        let world = FakeWorld(failures: .junkRootsUnreadable)
        let request = Fixture.junkRequest(world, categories: ["userCaches", "userLogs", "devHomebrew"])
        let events = try await collect(FakeJunkScanner(world: world).scan(request))
        guard case .finished(let result) = events.last else { Issue.record("no finished"); return }
        #expect(result.categories.count == 3)
        #expect(result.categories.allSatisfy { $0.access == .posixDenied && $0.items.isEmpty })
        let progress = events.compactMap { if case .progress(let p) = $0 { p } else { nil } }
        #expect(progress.count == 3 && progress.allSatisfy { $0.itemsFound == 0 })
    }

    @Test("disk scan failure: three progress events, then rootUnreadable(EACCES)")
    func diskScanFails() async throws {
        let world = FakeWorld(failures: .diskScanFails)
        let events = try await collect(FakeDiskScanner(world: world).scan(Fixture.startupScan(world)))
        #expect(events.count == 4)
        guard case .failed(.rootUnreadable(let code)) = events.last else { Issue.record("no failure"); return }
        #expect(code == EACCES)
        #expect(!events.contains { $0.isFinished })
    }

    @Test("the backup SSD disappears: targets, usage, scans, roots and the monitor all notice")
    func volumeDisappears() async throws {
        let world = FakeWorld()
        let volumes = FakeVolumes(world: world)
        let ssd = URL(filePath: "/Volumes/백업 SSD", directoryHint: .isDirectory)
        let uuid = "8A41D2F3-6B7C-4D8E-9F01-23456789ABCD"
        let monitor = volumes.changes()
        await FakeSafetyPolicy(world: world).updateVolumes(await volumes.scanTargets())
        #expect(try FakeSafetyPolicy(world: world).makeRoot(.diskMapVolume(volumeUUID: uuid)).get().canonicalPath
                == "/Volumes/백업 SSD")
        world.setFailures(.volumeDisappears)
        #expect(await volumes.scanTargets().map(\.name) == ["Macintosh HD", "Time Machine"])
        await #expect(throws: GlintError.volumeDisappeared(path: "/Volumes/백업 SSD")) {
            _ = try await volumes.usage(for: ssd)
        }
        let request = ScanRequest(root: .volume(ssd), fullDiskAccess: .granted, ignore: world.ignoreMatcher, deny: [])
        let events = try await collect(FakeDiskScanner(world: world).scan(request))
        #expect(events.count == 2)
        guard case .failed(.volumeDisappeared) = events.last else { Issue.record("no failure"); return }
        #expect(FakeSafetyPolicy(world: world).makeRoot(.diskMapVolume(volumeUUID: uuid)) == .failure(.vanished))
        #expect(Fixture.junk(world, categories: ["volumeTrash"]).categories.first?.items.isEmpty == true)
        world.setFailures([])
        #expect(try await take(2, from: monitor) == [.unmounted(ssd), .mounted(ssd)])
        #expect(await volumes.scanTargets().count == 3)
    }

    @Test("partial disposal: 2nd item busy, 3rd item half removed, the rest removed")
    func partialDisposalFailure() async throws {
        let world = FakeWorld(failures: .partialDisposalFailure)
        let candidates = try Fixture.candidates(world, "userLogs", ["zoom.us", "Docker Desktop", "CoreSimulator",
                                                                    "Homebrew"])
        let (_, events) = try await Fixture.run(world, candidates)
        let results = try Fixture.report(events).results
        #expect(results.map(\.outcome) == [.removed, .failed, .partial, .removed])
        #expect(results[1].failure == .refused(.busy))
        #expect(results[2].freedBytes == 260_000_000)
        guard case .partial(let remaining, _, let code) = results[2].failure else { Issue.record("no partial"); return }
        #expect(remaining == 3 && code == EBUSY)
        #expect(world.item(at: candidates[1].path) != nil)
        #expect(world.size(of: candidates[2].path)?.bytes == 260_000_000)
        let recorded = world.deletionRecords.filter { $0.phase == .result }
        #expect(recorded.map(\.outcome) == [.removed, .failed, .partial, .removed])
        #expect(recorded[2].error?.contains("partial") == true)
    }

    @Test("ignore list unavailable: the store throws, disposal fails closed, reset() recovers")
    func ignoreListUnavailable() async throws {
        let world = FakeWorld()
        let candidates = try Fixture.candidates(world, "userLogs", ["zoom.us", "Docker Desktop"])
        world.setFailures(.ignoreListUnavailable)
        let store = FakeIgnoreStore(world: world)
        let error = GlintError.ignoreListUnavailable(path: Fixture.sample.supportDirectory + "/ignore-list.json")
        await #expect(throws: error) { _ = try await store.load() }
        await #expect(throws: error) { try await store.add([] ) }
        await #expect(throws: error) { try await store.remove(ids: []) }
        await #expect(throws: error) { try await store.removeAll(addedFrom: .cleanup) }
        let (_, events) = try await Fixture.run(world, candidates)
        let results = try Fixture.report(events).results
        #expect(results.allSatisfy { $0.outcome == .failed && $0.failure == .error(error) })
        #expect(candidates.allSatisfy { world.item(at: $0.path) != nil })
        #expect(world.deletionRecords.isEmpty)
        // reset() is the way out: an empty list, the unavailable state cleared.
        try await store.reset()
        #expect(!world.failures.contains(.ignoreListUnavailable))
        #expect(try await store.load().rules.isEmpty && world.ignoreRules.isEmpty)
    }

    @Test("deletion log full: append throws, every item fails at its intent, nothing is disposed")
    func deletionLogFails() async throws {
        let world = FakeWorld()
        let candidates = try Fixture.candidates(world, "userLogs", ["zoom.us"])
        world.setFailures(.deletionLogFails)
        let record = DeletionRecord(ts: world.now, runID: world.nextUUID(), phase: .intent, module: .cleanup,
                                    origin: candidates[0].origin, path: candidates[0].path,
                                    fingerprint: candidates[0].fingerprint, bytes: 1, method: .removePermanently)
        await #expect(throws: GlintError.self) { try await FakeDeletionLog(world: world).append(record) }
        let (_, events) = try await Fixture.run(world, candidates)
        let result = try #require(try Fixture.report(events).results.first)
        #expect(result.outcome == .failed)
        guard case .error(.posix(let code, let operation, let path)) = result.failure else {
            Issue.record("unexpected failure \(String(describing: result.failure))")
            return
        }
        #expect(code == ENOSPC && operation == "write" && path.hasSuffix("/Logs/deletions-2026-10.jsonl"))
        #expect(world.item(at: candidates[0].path) != nil && world.deletionRecords.isEmpty)
    }

    @Test("tool failures: listings and previews throw, runs exit 1 and change nothing")
    func toolFails() async throws {
        let world = FakeWorld(failures: .toolFails)
        let tools = FakeToolRunner(world: world)
        await #expect(throws: GlintError.self) { _ = try await tools.list(.unavailableSimulators) }
        await #expect(throws: GlintError.self) { _ = try await tools.preview(.brewCleanup) }
        let result = await tools.run(.simctlDelete(udids: ["1F3A6C2E-8B4D-4E1F-9A7B-3C5D2E1F0A9B"]))
        #expect(result.exitStatus == 1 && !result.stderrTail.isEmpty)
        world.setFailures([])
        #expect(try await tools.list(.unavailableSimulators).count == 2)
    }

    @Test("corrupt documents: load keeps the bad copy aside and returns the default, never throws")
    func corruptDocuments() async throws {
        let world = FakeWorld()
        let store = FakeDocumentStore(url: Fixture.sample.supportFile("last-scans.json"),
                                      initial: try await Services.fake(world: world).lastScans.load(),
                                      defaultValue: [], world: world)
        #expect(try await !store.load().isEmpty)
        world.setFailures(.corruptDocuments)
        #expect(try await store.load().isEmpty && store.keptCorruptCopies == 1)
        let summary = ModuleScanSummary(module: .clutter, finishedAt: world.now, totalBytes: 1, itemCount: 1)
        world.setFailures([])
        try await store.save([summary])
        #expect(try await store.load() == [summary])
    }

    @Test("unreadable documents: load and save throw corruptStore")
    func documentsUnreadable() async throws {
        let world = FakeWorld(failures: .documentsUnreadable)
        let store = Services.fake(world: world).lastScans
        let error = GlintError.corruptStore(path: Fixture.sample.supportDirectory + "/last-scans.json")
        await #expect(throws: error) { _ = try await store.load() }
        await #expect(throws: error) { try await store.save([]) }
    }

    @Test("workspace refuses: settings links fail, the folder panel is cancelled, calls are still recorded")
    func workspaceRefuses() async {
        let world = FakeWorld(failures: .workspaceRefuses)
        let workspace = FakeWorkspace(world: world)
        #expect(await workspace.openFullDiskAccessSettings() == false)
        #expect(await workspace.openLoginItemsSettings() == false)
        #expect(await workspace.chooseFolder() == nil)
        #expect(world.calls == [.openFullDiskAccessSettings, .openLoginItemsSettings, .chooseFolder])
    }

    @Test("every switch at once still lets every stream finish")
    func allSwitches() async throws {
        let world = FakeWorld(failures: .all)
        let services = Services.fake(world: world)
        _ = try await collect(services.junk.scan(Fixture.junkRequest(world)))
        _ = try await collect(services.disk.scan(Fixture.startupScan(world)))
        _ = try await collect(services.clutter.scan(ClutterRequest(ignore: world.ignoreMatcher)))
        let plan = await services.disposal.plan(try Fixture.candidates(FakeWorld(), "userLogs", ["zoom.us"]),
                                                module: .cleanup, settings: DisposalSettings())
        _ = try await collect(services.disposal.execute(plan))
        #expect(world.activeStreamCount == 0)
        #expect(FakeFailures.all.rawValue == (1 << 17) - 1)
    }
}
