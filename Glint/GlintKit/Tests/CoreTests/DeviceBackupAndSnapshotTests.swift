import Darwin
import Foundation
import GlintCore
import Testing

/// Snapshot rows from `tmutil listlocalsnapshots /` (or a failure when `fails`).
private final class SnapshotTools: ToolRunning, Sendable {
    let dates: [String]
    let fails: Bool
    init(_ dates: [String], fails: Bool = false) {
        self.dates = dates
        self.fails = fails
    }
    func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview { ToolPreview(command: command, affectedItems: []) }
    func run(_ command: ToolCommand) async -> ToolResult { ToolResult(command: command, exitStatus: 0, stderrTail: "", durationSeconds: 0) }
    func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] {
        if fails { throw GlintError.toolFailed(command: "tmutil", status: 1, stderr: "boom") }
        guard listing == .localSnapshots else { return [] }
        return dates.map { SimulatorDevice(id: $0, name: "com.apple.TimeMachine.\($0).local", runtime: "/", state: "local", isAvailable: true) }
    }
    func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? { nil }
    func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState { LaunchdDomainState() }
}

@Suite struct DeviceBackupAndSnapshotTests {
    static func definition(_ id: String) -> JunkCategoryDefinition { GlintJunkCatalog.catalog.first { $0.id == id }! }

    static func scan(_ fx: Fixture, _ id: String, tools: (any ToolRunning)? = nil) async -> JunkCategoryResult? {
        let policy = SafetyPolicy(environment: fx.environment(),
                                  catalog: RootCatalog(junkRoots: GlintJunkCatalog.catalog.rootCatalog))
        let scanner = JunkScanner(catalog: [definition(id)], policy: policy, tools: tools)
        let request = JunkScanRequest(categories: [id], ignore: .empty(), fullDiskAccess: .granted)
        for await event in scanner.scan(request) {
            if case .categoryFinished(let r) = event { return r }
        }
        return nil
    }

    static let backups = "home/Library/Application Support/MobileSync/Backup"

    // MARK: iOS backups

    @Test func aBackupCarriesItsDeviceNameDateAndDeviceKey() async throws {
        let fx = try Fixture()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        try fx.file(Self.backups + "/00008110-AAA/Manifest.db", bytes: 8192)
        try Self.writeInfo(fx, "00008110-AAA", ["Device Name": "재우의 iPhone", "Product Type": "iPhone16,1",
                                                 "Last Backup Date": date, "Unique Identifier": "00008110-AAA"])
        try fx.file(Self.backups + "/00008110-AAA-20260101-101010/Manifest.db", bytes: 4096)
        try Self.writeInfo(fx, "00008110-AAA-20260101-101010", ["Device Name": "재우의 iPhone", "Product Type": "iPhone16,1",
                                                                 "Target Identifier": "00008110-AAA"])

        let result = try #require(await Self.scan(fx, "iosBackups"))

        let item = try #require(result.items.first { $0.displayName == "00008110-AAA" })
        #expect(item.detail == "재우의 iPhone")
        #expect(item.deviceBackup == DeviceBackupInfo(deviceName: "재우의 iPhone", productType: "iPhone16,1",
                                                      lastBackupDate: date, deviceKey: "00008110-AAA"))
        #expect(Set(result.items.map(\.groupKey)) == ["00008110-AAA"])
        #expect(result.items.allSatisfy { !$0.isSmartSelected })
    }

    @Test func aMissingInfoPlistLeavesAPlainRowAndABrokenOneSaysItCouldNotBeRead() async throws {
        let fx = try Fixture()
        try fx.file(Self.backups + "/NoInfo/Manifest.db", bytes: 4096)
        try fx.file(Self.backups + "/Broken/Info.plist", bytes: 64, fill: 0x7B)
        try fx.file(Self.backups + "/Empty/Manifest.db", bytes: 4096)
        try Self.writeInfo(fx, "Empty", [:])
        try fx.dir(Self.backups + "/Linked")
        try fx.symlink(Self.backups + "/Linked/Info.plist", to: "../Empty/Info.plist")

        let result = try #require(await Self.scan(fx, "iosBackups"))

        #expect(result.items.count == 4)
        #expect(result.items.allSatisfy { $0.groupKey == nil && $0.deviceBackup == nil })
        let details = Dictionary(uniqueKeysWithValues: result.items.map { ($0.displayName, $0.detail) })
        #expect(details["NoInfo"] == .some(nil))
        #expect(details["Empty"] == .some(nil))
        #expect(details["Broken"] == GlintJunkCatalog.backupUnreadableDetail)
        #expect(details["Linked"] == GlintJunkCatalog.backupUnreadableDetail)   // never followed, so never read
    }

    @Test func readerFallsBackToNameAndProductForTheKey() {
        let info = DeviceBackupReader.info(from: ["Device Name": "iPad", "Product Type": "iPad13,4"])

        #expect(info?.deviceKey == "iPad|iPad13,4")
        #expect(DeviceBackupReader.info(from: ["Unrelated": 1]) == nil)
    }

    // MARK: Local snapshots

    @Test func snapshotCategoryIsAnUnselectedHighRiskToolRowOffByDefault() {
        let def = Self.definition(GlintJunkCatalog.localSnapshotsID)
        #expect(def.roots == [.tool(.localSnapshots)])
        #expect(def.disposal == .tool(.tmutilDeleteLocalSnapshot(date: "")))
        #expect(def.risk == .high && !def.enabledByDefault && def.smartSelect == [.never])
    }

    @Test func eachListedSnapshotIsARowWithItsDateAndOwnCommand() async throws {
        let fx = try Fixture()
        let tools = SnapshotTools(["2026-10-21-093012", "2026-10-22-071500"])

        let result = try #require(await Self.scan(fx, GlintJunkCatalog.localSnapshotsID, tools: tools))

        #expect(result.access == .readable)
        #expect(result.items.map(\.displayName) == ["com.apple.TimeMachine.2026-10-22-071500.local",
                                                    "com.apple.TimeMachine.2026-10-21-093012.local"])
        let first = try #require(result.items.first)
        #expect(first.candidate.preferredDisposal == .tool(.tmutilDeleteLocalSnapshot(date: "2026-10-22-071500")))
        #expect(!first.isSmartSelected && first.uncheckedReason == .highRisk)
        #expect(first.allocatedBytes == 0 && result.totalBytes == 0)
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour, components.minute, components.second) = (2026, 10, 22, 7, 15, 0)
        #expect(first.modifiedAt == Calendar.current.date(from: components))
        #expect(Set(result.items.map(\.id)).count == 2)
    }

    @Test func snapshotRowsNeedATool() async throws {
        let fx = try Fixture()
        let none = try #require(await Self.scan(fx, GlintJunkCatalog.localSnapshotsID))
        let failing = try #require(await Self.scan(fx, GlintJunkCatalog.localSnapshotsID, tools: SnapshotTools([], fails: true)))

        #expect(none.items.isEmpty && none.access == .absent)
        #expect(failing.items.isEmpty && failing.issues.total > 0)
        #expect(failing.access == .unreadable)   // a failed listing is never "no snapshots"
    }

    @Test func cleanupReadsASnapshotDateExactlyAsPerformanceDoes() {
        for id in ["2026-10-21-093012", "2026-03-29-023000", "2026-12-31-235959"] {
            #expect(JunkScanner.snapshotDate(id) == LocalSnapshot.date(fromSnapshotDate: id))
            #expect(JunkScanner.snapshotDate(id) != nil)
        }
        #expect(JunkScanner.snapshotDate("not-a-date") == nil)
    }

    @Test func aSnapshotRowIsDisposedByItsToolCommand() async throws {
        let fx = try Fixture()
        let tools = SnapshotTools(["2026-10-21-093012"])
        let result = try #require(await Self.scan(fx, GlintJunkCatalog.localSnapshotsID, tools: tools))
        let policy = SafetyPolicy(environment: fx.environment())
        let engine = DisposalEngine(policy: policy, ignoreStore: InMemoryIgnoreStore(),
                                    log: JSONLDeletionLog(directory: fx.root.appending(path: "logs")), tools: tools)

        let plan = await engine.plan(result.items.map(\.candidate), module: .cleanup, settings: DisposalSettings())
        var outcomes: [DisposalOutcome] = []
        for await event in engine.execute(plan) { if case .item(let r) = event { outcomes.append(r.outcome) } }

        #expect(plan.items.map(\.method) == [.tool(.tmutilDeleteLocalSnapshot(date: "2026-10-21-093012"))])
        #expect(outcomes == [.removed])
    }

    static func writeInfo(_ fx: Fixture, _ backup: String, _ plist: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try fx.dir(backups + "/" + backup)
        try data.write(to: fx.root.appending(path: backups + "/" + backup + "/Info.plist"))
    }
}
