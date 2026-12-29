import Foundation
import GlintCore
@testable import GlintFakes
@testable import GlintFeatures
import Testing

/// 기록: deletion records grouped into runs, Put Back through the store, last scans.
@Suite("History store") struct HistoryStoreTests {
    @Test func supportSummaryOnlyEmitsVersionNumbers() {
        let os = OperatingSystemVersion(majorVersion: 26, minorVersion: 5, patchVersion: 1)
        #expect(SupportSummary.make(version: "0.1.0", build: "4", system: os) == "Glint 0.1.0 (4) · macOS 26.5.1")
        let summary = SupportSummary.make(version: "/Users/fixture/test.bin", build: "key@example.com", system: os)
        #expect(summary == "Glint — (—) · macOS 26.5.1")
    }

    @Test func restoreSavedFileWhenReceiptCannotBeWritten() async throws {
        let world = FakeWorld()
        let services = Services.fake(timing: .instant, world: world)
        let scan = FakeJunkScanner(world: world).result(for: JunkScanRequest(
            categories: ["mailDownloads"], ignore: world.ignoreMatcher, fullDiskAccess: .granted))
        let plan = await services.disposal.plan(scan.categories.flatMap(\.items).map(\.candidate), module: .cleanup,
                                                settings: DisposalSettings(alwaysTrash: true))
        for await _ in services.disposal.execute(plan) {}
        let store = HistoryStore(services: services)
        await store.load()
        let item = try #require(store.runs.first?.items.first { $0.isInTrash })
        world.setFailures(.deletionLogFails)
        await store.putBack(item)
        #expect(store.isRestored(item) && store.restoreReceiptFailed)
        #expect(world.item(at: item.path) != nil)
        let cold = HistoryStore(services: services)
        await cold.load()
        #expect(cold.missing.contains(item.id) && !cold.canPutBack(item))
    }

    private static let t0 = Date(timeIntervalSince1970: 1_792_627_200)

    private static func record(_ run: UUID, _ phase: DeletionPhase, _ path: String, bytes: ByteCount,
                               outcome: DisposalOutcome? = nil, freed: ByteCount = 0, trashedPath: String? = nil,
                               module: Module = .cleanup, minutes: Double) -> DeletionRecord {
        DeletionRecord(ts: t0.addingTimeInterval(minutes * 60), runID: run, phase: phase, module: module,
                       origin: .junk(category: "userCaches"), path: path,
                       fingerprint: Fingerprint(fsid: 1, inode: UInt64(abs(path.hashValue % 100_000)), fileType: 0o040000,
                                                allocatedBytes: bytes, mtimeNanoseconds: 0, linkCount: 1, ownerUID: 501,
                                                flags: 0, birthtimeNanoseconds: 0),
                       bytes: bytes, method: trashedPath == nil ? .removePermanently : .moveToTrash,
                       outcome: outcome, trashedPath: trashedPath, freedBytes: freed)
    }

    @Test("records group into one run per runID, newest first; result wins over intent; interrupted items kept")
    func grouping() {
        let older = UUID(), newer = UUID()
        let records = [
            Self.record(older, .intent, "/u/Library/Caches/a", bytes: 100, minutes: 0),
            Self.record(older, .result, "/u/Library/Caches/a", bytes: 100, outcome: .removed, freed: 100, minutes: 1),
            Self.record(older, .intent, "/u/Library/Caches/b", bytes: 900, minutes: 1),
            Self.record(older, .result, "/u/Library/Caches/b", bytes: 900, outcome: .trashed,
                        trashedPath: "/u/.Trash/b", minutes: 2),
            Self.record(older, .intent, "/u/Library/Caches/c", bytes: 50, minutes: 2),   // crashed before the result
            Self.record(older, .intent, "/u/Library/Caches/d", bytes: 10, minutes: 3),
            Self.record(older, .result, "/u/Library/Caches/d", bytes: 10, outcome: .trashed,
                        trashedPath: "/u/.Trash/d", minutes: 3),
            Self.record(newer, .intent, "/u/Library/Logs/x", bytes: 300, module: .checkup, minutes: 60),
            Self.record(newer, .result, "/u/Library/Logs/x", bytes: 300, outcome: .failed, module: .checkup, minutes: 61),
            Self.record(newer, .intent, "/u/Library/Logs/y", bytes: 20, module: .checkup, minutes: 61),
            Self.record(newer, .result, "/u/Library/Logs/y", bytes: 20, outcome: .skipped, module: .checkup, minutes: 62),
        ]
        // Order of the input does not matter (the log returns newest first).
        let runs = HistoryStore.group(records.reversed())
        #expect(runs.map(\.id) == [newer, older])

        let first = runs[0]
        #expect(first.module == .checkup && first.items.count == 2)
        #expect(first.failedCount == 1 && first.skippedCount == 1 && first.freedBytes == 0 && first.trashedBytes == 0)
        #expect(first.startedAt == Self.t0.addingTimeInterval(60 * 60) && first.finishedAt == Self.t0.addingTimeInterval(62 * 60))

        let second = runs[1]
        #expect(second.items.map(\.name) == ["b", "d", "a", "c"])   // in the Trash first, then largest first
        #expect(second.items.map(\.outcome) == [.trashed, .trashed, .removed, nil])
        #expect(second.freedBytes == 100 && second.trashedBytes == 910)
        #expect(second.trashedCount == 2 && second.interruptedCount == 1 && second.failedCount == 0)
        #expect(second.items[1].isInTrash && !second.items[2].isInTrash && second.items[3].isInterrupted)
        #expect(HistoryStore.group([]).isEmpty)
    }

    @Test("a fake cleanup shows up as one run with the report's numbers; Put Back restores a trashed item once")
    func cleanupThenPutBack() async throws {
        let world = FakeWorld()
        let services = Services.fake(timing: .instant, world: world)
        let scan = FakeJunkScanner(world: world).result(for: JunkScanRequest(
            categories: ["userLogs", "mailDownloads"], ignore: world.ignoreMatcher, fullDiskAccess: .granted))
        let candidates = scan.categories.flatMap(\.items).map(\.candidate)
        try #require(candidates.count >= 2)
        let plan = await services.disposal.plan(candidates, module: .cleanup, settings: DisposalSettings(alwaysTrash: false))
        var report: DisposalReport?
        for await event in services.disposal.execute(plan) { if case .finished(let r) = event { report = r } }
        let finished = try #require(report)

        let store = HistoryStore(services: services)
        await store.load()
        #expect(store.hasLoaded)
        let run = try #require(store.runs.first)
        #expect(store.runs.count == 1 && run.id == plan.runID && run.module == .cleanup)
        #expect(run.items.count == finished.results.count && store.totalItemCount == finished.results.count)
        #expect(run.freedBytes == finished.freedBytes && run.trashedBytes == finished.trashedBytes)
        #expect(run.interruptedCount == 0)

        let trashed = try #require(run.items.first { $0.isInTrash })   // Mail downloads go to the Trash
        #expect(store.canPutBack(trashed) && store.restorableCount == run.trashedCount)
        #expect(!store.canPutBack(try #require(run.items.first { $0.outcome == .removed })))

        await store.putBack(trashed)
        #expect(store.isRestored(trashed) && !store.canPutBack(trashed))
        #expect(store.lastPutBack == .restored(name: trashed.name, to: trashed.path))
        #expect(world.item(at: trashed.path) != nil)

        await store.putBack(trashed)   // already restored: nothing happens
        #expect(store.lastPutBack == .restored(name: trashed.name, to: trashed.path))

        // A fresh app reads the receipt, even when intent and result share the same timestamp.
        let fresh = HistoryStore(services: services)
        await fresh.load()
        let again = try #require(fresh.runs.first?.items.first { $0.id == trashed.id })
        #expect(fresh.isRestored(again) && !fresh.canPutBack(again))
        #expect(again.record.restoredAt != nil)
        #expect(fresh.restorableCount == store.restorableCount)
        await fresh.putBack(again)
        #expect(fresh.lastPutBack == nil && fresh.failedPutBack.isEmpty)
    }

    @Test("the app's one store remembers a Put Back when the sheet loads again (no second, failing Put Back)")
    func appOwnedStoreKeepsPutBack() async throws {
        let world = FakeWorld()
        let services = Services.fake(timing: .instant, world: world)
        let scan = FakeJunkScanner(world: world).result(for: JunkScanRequest(
            categories: ["mailDownloads"], ignore: world.ignoreMatcher, fullDiskAccess: .granted))
        let plan = await services.disposal.plan(scan.categories.flatMap(\.items).map(\.candidate), module: .cleanup,
                                                settings: DisposalSettings(alwaysTrash: false))
        for await _ in services.disposal.execute(plan) {}

        let model = AppModel(services: services, mode: .fake, defaults: TestDefaults.suite("history"))
        await model.history.load()
        let trashed = try #require(model.history.runs.first?.items.first { $0.isInTrash })
        let before = model.history.restorableCount
        await model.history.putBack(trashed)
        #expect(model.history.restorableCount == before - 1)

        await model.history.load()   // the sheet is opened again
        let again = try #require(model.history.runs.first?.items.first { $0.id == trashed.id })
        #expect(model.history.isRestored(again) && !model.history.canPutBack(again))
        #expect(model.history.restorableCount == before - 1)
    }

    @Test("the sheet's entrance plays once per set of records: a reload or a Put Back keeps it, a new run plays again")
    func revealTokenFollowsTheRecords() async throws {
        let world = FakeWorld()
        let services = Services.fake(timing: .instant, world: world)
        func run(_ categories: [String]) async {
            let scan = FakeJunkScanner(world: world).result(for: JunkScanRequest(
                categories: categories, ignore: world.ignoreMatcher, fullDiskAccess: .granted))
            let plan = await services.disposal.plan(scan.categories.flatMap(\.items).map(\.candidate), module: .cleanup,
                                                    settings: DisposalSettings(alwaysTrash: false))
            for await _ in services.disposal.execute(plan) {}
        }
        await run(["mailDownloads"])
        let store = HistoryStore(services: services)
        await store.load()
        let first = HistoryScreen.revealToken(store)

        let trashed = try #require(store.runs.first?.items.first { $0.isInTrash })
        await store.putBack(trashed)
        await store.load()   // the sheet is opened again over the same records
        #expect(HistoryScreen.revealToken(store) == first)

        await run(["userLogs"])
        await store.load()
        #expect(store.runs.count == 2)
        #expect(HistoryScreen.revealToken(store) != first)
    }

    @Test("a checkup run reads 점검 in 기록, with the done screen's amount and items, tool rows included")
    func checkupRunMatchesDoneScreen() async throws {
        let world = FakeWorld(sample: .standard)
        let model = AppModel(services: Services.fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.advanced("history-checkup"))
        model.checkup.scan()
        await model.checkup.awaitTask()
        let plan = await model.checkup.plan()
        let toolRows = plan.cleanup?.items.filter { if case .tool = $0.method { true } else { false } } ?? []
        try #require(!toolRows.isEmpty)                  // simctl's unavailable simulators are in the default run
        model.checkup.run(plan)
        await model.checkup.awaitTask()
        let report = try #require(model.checkup.report)
        try #require(report.skippedCount == 0)

        await model.history.load()
        let run = try #require(model.history.runs.first)
        #expect(model.history.runs.count == 1)
        #expect(run.module == .checkup)
        #expect(run.items.count == report.cleanedCount)
        #expect(run.freedBytes == report.freedBytes && run.trashedBytes == report.trashedBytes)
        #expect(run.cleanedBytes == report.cleanedBytes)
        let toolItems = run.items.filter(\.isToolRow)
        #expect(Set(toolItems.map(\.path)) == Set(toolRows.map(\.candidate.path)))
        #expect(toolItems.allSatisfy { $0.outcome == .removed && $0.freedBytes == $0.bytes && !$0.isInTrash })
        // Named as 정리's review names them, never by the device's UDID folder.
        #expect(toolItems.allSatisfy { $0.name == CleanupCopy.categoryTitle("xcodeSimulators") })
        #expect(run.items.filter { !$0.isToolRow }.allSatisfy { $0.name == ($0.path as NSString).lastPathComponent })
        // The audit log has the same records: reconcile finds nothing interrupted.
        #expect(await model.services.disposal.reconcile().isEmpty)
    }

    @Test("a run started on 정리's own screen stays 정리, and its tool rows are on record too")
    func cleanupRunKeepsItsModule() async throws {
        let world = FakeWorld(sample: .standard)
        let model = AppModel(services: Services.fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.suite("history-cleanup"))
        let scan = FakeJunkScanner(world: world).result(for: JunkScanRequest(
            categories: ["xcodeSimulators"], ignore: world.ignoreMatcher, fullDiskAccess: .granted))
        let candidates = scan.categories.flatMap(\.items).map(\.candidate)
        let plan = await model.services.disposal.plan(candidates, module: .cleanup, settings: DisposalSettings())
        let tools = plan.items.filter { if case .tool = $0.method { true } else { false } }
        try #require(!tools.isEmpty)
        model.cleanup.clean(plan)
        await model.cleanup.awaitTask()
        let report = try #require(model.cleanup.report)

        await model.history.load()
        let run = try #require(model.history.runs.first)
        #expect(run.module == .cleanup)
        #expect(run.items.count == report.results.count)
        #expect(run.freedBytes == report.freedBytes)
    }

    @Test("tool results become result records of the planned rows, stamped with the run's end")
    func toolRecords() throws {
        let world = FakeWorld(sample: .standard)
        let scan = FakeJunkScanner(world: world).result(for: JunkScanRequest(
            categories: ["xcodeSimulators"], ignore: world.ignoreMatcher, fullDiskAccess: .granted))
        let candidate = try #require(scan.categories.flatMap(\.items).map(\.candidate).first {
            if case .tool = $0.preferredDisposal { true } else { false }
        })
        let plan = DisposalPlan(runID: UUID(), module: .checkup, createdAt: Self.t0,
                                items: [PlannedDisposal(candidate: candidate, method: candidate.preferredDisposal)],
                                refused: [], needsAdmin: [], cloudSynced: [], estimatedBytes: candidate.allocatedBytes,
                                trashBoundBytes: 0)
        let done = DisposalItemResult(id: candidate.id, origin: candidate.origin, path: candidate.path,
                                      method: candidate.preferredDisposal, outcome: .removed,
                                      freedBytes: candidate.allocatedBytes)
        let stranger = DisposalItemResult(id: "another-volume:1", origin: candidate.origin,
                                          path: "/elsewhere", method: candidate.preferredDisposal, outcome: .removed,
                                          freedBytes: 1)
        let records = RecordingDisposal.toolRecords([done, stranger], of: plan, at: Self.t0)
        let record = try #require(records.first)
        #expect(records.count == 1)                      // only rows of this plan
        #expect(record.phase == .result && record.runID == plan.runID && record.module == .checkup)
        #expect(record.path == candidate.path && record.bytes == candidate.allocatedBytes)
        #expect(record.outcome == .removed && record.freedBytes == candidate.allocatedBytes && record.trashedPath == nil)
        #expect(record.ts == Self.t0)
    }

    @Test("a tool's row is named by its category, not by the UDID or disk image id its path ends in")
    func toolRowNames() throws {
        let run = UUID()
        let devices = "/Users/someone/Library/Developer/CoreSimulator/Devices/1F3A6C2E-8B4D-4E1F-9A7B-3C5D2E1F0A9B"
        let image = "/Library/Developer/CoreSimulator/Images/A7D2E9C4-6B1F-4E8A-9D3C-2F5B8E1A7C6D.dmg"
        var simulator = Self.record(run, .result, devices, bytes: 4_100_000_000, outcome: .removed, freed: 4_100_000_000,
                                    minutes: 0)
        simulator.origin = .junk(category: "xcodeSimulators")
        simulator.method = .tool(.simctlDelete(udids: ["1F3A6C2E-8B4D-4E1F-9A7B-3C5D2E1F0A9B"]))
        var runtime = Self.record(run, .result, image, bytes: 7_000_000_000, outcome: .removed, freed: 7_000_000_000,
                                  minutes: 0)
        runtime.origin = .junk(category: "simulatorRuntimes")
        runtime.method = .tool(.simctlRuntimeDelete(identifier: "A7D2E9C4-6B1F-4E8A-9D3C-2F5B8E1A7C6D", dryRun: false))
        let records = [simulator, runtime,
                       Self.record(run, .result, "/Users/someone/Library/Caches/com.example.app", bytes: 1_000,
                                   outcome: .removed, freed: 1_000, minutes: 0)]
        let items = try #require(HistoryStore.group(records).first?.items)
        let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0) })
        #expect(byPath[devices]?.name == CleanupCopy.categoryTitle("xcodeSimulators") && byPath[devices]?.isToolRow == true)
        #expect(byPath[image]?.name == CleanupCopy.categoryTitle("simulatorRuntimes") && byPath[image]?.isToolRow == true)
        let plain = try #require(byPath["/Users/someone/Library/Caches/com.example.app"])
        #expect(plain.name == "com.example.app" && !plain.isToolRow)
    }

    @Test("a put-back that needs the helper, or that the helper could not prove, says so and is not a Full Disk Access problem")
    func helperPutBackReasons() {
        let run = UUID()
        let record = Self.record(run, .result, "/Library/LaunchDaemons/com.vendor.d.plist", bytes: 400, outcome: .trashed,
                                 trashedPath: "/Users/me/.Trash/com.vendor.d.plist", module: .applications, minutes: 0)
        let item = HistoryStore.Item(id: "\(run.uuidString)|\(record.path)", record: record, outcome: .trashed)
        let needsHelper = GlintError.needsAdministrator(path: record.path)
        let unproven = GlintError.blockedBySafetyPolicy(path: "/Users/me/.Trash/com.vendor.d.plist", refusal: .changed(DisposalEngine.trashContents))

        let held = GlintError.toolFailed(command: "helper restore", status: -1, stderr: "\(HelperReason.notRoots); \(HelperReason.heldByTheHelper)")

        #expect(HistoryStore.reason(needsHelper, item: item).contains("관리자 헬퍼"))
        #expect(HistoryStore.reason(unproven, item: item).contains("확인할 수 없어서"))
        #expect(HistoryStore.reason(held, item: item).contains("다시 시도하면"))
        let silent = GlintError.toolFailed(command: DisposalEngine.helperNoAnswerCommand, status: -1, stderr: "no reply from the helper")
        #expect(HistoryStore.reason(silent, item: item).contains("응답하지 않았어요"))
        let noProgram = GlintError.blockedBySafetyPolicy(path: "/Users/me/.Trash/com.vendor.d.plist", refusal: .changed(DisposalEngine.jobProgram))
        #expect(HistoryStore.reason(noProgram, item: item).contains("앱을 먼저 되돌리거나"))
        #expect(!HistoryStore.isAccessError(needsHelper))
        #expect(!HistoryStore.isAccessError(unproven))
        #expect(HistoryStore.isAccessError(.permissionDenied(path: "/x", posixCode: EPERM)))
    }

    @Test("last scans come newest first; an empty log gives no runs")
    func lastScans() async {
        let store = HistoryStore(services: .fake())
        await store.load()
        #expect(store.runs.isEmpty)
        #expect(!store.lastScans.isEmpty)
        #expect(store.lastScans.map(\.finishedAt) == store.lastScans.map(\.finishedAt).sorted(by: >))
        #expect(store.lastScansError == nil)
    }

    @Test("an unreadable last-scans document is reported, not thrown")
    func lastScansUnreadable() async {
        let store = HistoryStore(services: .fake(world: FakeWorld(failures: .documentsUnreadable)))
        await store.load()
        #expect(store.lastScans.isEmpty && store.lastScansError != nil)
    }

    @Test("dates, sizes and counts read in Korean")
    func text() {
        #expect(RecordText.count(3_408) == "3,408")
        #expect(RecordText.bytes(12_400_000_000) == "12.4 GB")
        let day = RecordText.day(Self.t0)
        #expect(day.hasPrefix("2026. 10.") && day.hasSuffix("."))
        #expect(RecordText.time(Self.t0).contains("오전") || RecordText.time(Self.t0).contains("오후"))
        #expect(RecordText.relative(Date().addingTimeInterval(-3 * 86_400)) == "3일 전")
        // Calendar days, never weeks: 기록 and the menu bar window name the same day the same way (§12.1, §10.14).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .gmt
        let now = Self.t0.addingTimeInterval(13 * 86_400)
        #expect(RecordText.relative(Self.t0, now: now, calendar: calendar) == "13일 전")
        #expect(RecordText.relative(Self.t0, now: now, calendar: calendar)
                == MenuBarRules.relativeDays(MenuBarRules.daysSince(Self.t0, now: now, calendar: calendar)))
        #expect(RecordText.relative(Self.t0, now: Self.t0.addingTimeInterval(86_400), calendar: calendar) == "어제")
        #expect(RecordText.relative(Self.t0, now: Self.t0.addingTimeInterval(2 * 3600), calendar: calendar) == "2시간 전")
        #expect(RecordText.relativeDays(from: Self.t0, now: Self.t0.addingTimeInterval(60), calendar: calendar) == "오늘")
        #expect(RecordText.relativeDays(29) == "29일 전" && RecordText.relativeDays(102) == "3개월 전")
        #expect(RecordText.relativeDays(400) == "1년 전")
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let trimmed = home.hasSuffix("/") ? String(home.dropLast()) : home
        #expect(RecordText.abbreviated(trimmed + "/Library/Caches") == "~/Library/Caches")
        #expect(RecordText.abbreviated("/Library/Caches") == "/Library/Caches")
    }
}
