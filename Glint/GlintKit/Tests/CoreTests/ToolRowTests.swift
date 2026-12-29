import Darwin
import Foundation
import GlintCore
import Synchronization
import Testing

/// Tool-backed junk categories: a child becomes an item only when simctl reports it, and carries the tool command.
@Suite struct ToolRowTests {
    static let udidA = "1F3A6C2E-8B4D-4E1F-9A7B-3C5D2E1F0A9B"
    static let udidB = "7C2D9E4F-1A3B-4C5D-8E6F-0A1B2C3D4E5F"
    static let imageID = "A7D2E9C4-6B1F-4E8A-9D3C-2F5B8E1A7C6D"
    static let simRuntime = "com.apple.CoreSimulator.SimRuntime.iOS-17-5"
    static let devices = "home/Library/Developer/CoreSimulator/Devices"
    static let images = "home/Library/Developer/CoreSimulator/Images"

    final class RowTools: ToolRunning, Sendable {
        let rows: [ToolListing: [SimulatorDevice]]
        let listingFails: Bool
        let commands = Mutex<[ToolCommand]>([])
        let listings = Mutex<Int>(0)
        init(rows: [ToolListing: [SimulatorDevice]], listingFails: Bool = false) {
            self.rows = rows
            self.listingFails = listingFails
        }
        func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview { ToolPreview(command: command, affectedItems: []) }
        func run(_ command: ToolCommand) async -> ToolResult {
            commands.withLock { $0.append(command) }
            return ToolResult(command: command, exitStatus: 0, stderrTail: "", durationSeconds: 0.01)
        }
        func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] {
            listings.withLock { $0 += 1 }
            if listingFails { throw GlintError.toolFailed(command: "xcrun simctl list -j", status: 69, stderr: "licence not accepted") }
            return rows[listing] ?? []
        }
        func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? { nil }
        func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState { LaunchdDomainState() }
    }

    struct SimulatorRunning: RunningAppsProviding {
        func runningOwner(matching hint: OwnerHint) async -> String? {
            hint.bundleIDs.contains("com.apple.iphonesimulator") ? "Simulator" : nil
        }
    }

    static let catalog: [JunkCategoryDefinition] = [
        .init(id: "xcodeSimulators", group: "developer",
              roots: [.children(of: "~/Library/Developer/CoreSimulator/Devices", requiresFullDiskAccess: false),
                      .tool(.unavailableSimulators)],
              risk: .low, disposal: .tool(.simctlDelete(udids: [])), smartSelect: [.always, .ownerNotRunning],
              skipWhileRunning: ["com.apple.iphonesimulator"]),
        // The live root is /Library/Developer/CoreSimulator/Images (outside any fixture): the same rules over a home folder.
        .init(id: "simulatorRuntimes", group: "developer",
              roots: [.children(of: "~/Library/Developer/CoreSimulator/Images", requiresFullDiskAccess: false),
                      .tool(.unusableRuntimes)],
              risk: .medium, disposal: .tool(.simctlRuntimeDelete(identifier: "", dryRun: false)), smartSelect: [.never]),
    ]

    static func scan(_ fx: Fixture, _ category: String = "xcodeSimulators", tools: (any ToolRunning)?,
                     running: any RunningAppsProviding = NoRunningApps()) async -> JunkCategoryResult? {
        let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: catalog.rootCatalog))
        let scanner = JunkScanner(catalog: catalog, policy: policy, runningApps: running, tools: tools)
        var out: JunkCategoryResult?
        for await event in scanner.scan(JunkScanRequest(categories: [category], ignore: .empty(), fullDiskAccess: .unknown)) {
            if case .categoryFinished(let r) = event { out = r }
        }
        return out
    }

    static func unavailable(_ ids: [String]) -> [ToolListing: [SimulatorDevice]] {
        [.unavailableSimulators: ids.map { SimulatorDevice(id: $0, name: "iPhone 15", runtime: simRuntime, state: "Shutdown", isAvailable: false) }]
    }

    @Test func onlyListedDevicesBecomeItemsWithTheirCommand() async throws {
        let fx = try Fixture()
        try fx.file("\(Self.devices)/\(Self.udidA)/data/x.bin", bytes: 8192)
        try fx.file("\(Self.devices)/\(Self.udidB)/data/y.bin", bytes: 8192)
        try fx.file("\(Self.devices)/device_set.plist", bytes: 100)
        let tools = RowTools(rows: Self.unavailable([Self.udidA]))
        let result = try #require(await Self.scan(fx, tools: tools))
        #expect(result.access == .readable && result.items.count == 1 && result.issues.total == 0)
        let item = try #require(result.items.first)
        #expect(item.displayName == "iPhone 15" && item.detail == "iOS 17.5" && item.isSmartSelected)
        #expect(item.candidate.preferredDisposal == .tool(.simctlDelete(udids: [Self.udidA])))
        #expect(item.allocatedBytes == 8192 && item.candidate.path.hasSuffix(Self.udidA) && !item.candidate.needsAdmin)
    }

    @Test func withoutAToolRunnerTheCategoryIsAbsent() async throws {
        let fx = try Fixture()
        try fx.file("\(Self.devices)/\(Self.udidA)/data/x.bin", bytes: 8192)
        let result = try #require(await Self.scan(fx, tools: nil))
        #expect(result.access == .absent && result.items.isEmpty)
    }

    @Test func simctlIsNotAskedForAMissingOrEmptyFolder() async throws {
        let fx = try Fixture()
        let tools = RowTools(rows: Self.unavailable([Self.udidA]))
        let missing = try #require(await Self.scan(fx, tools: tools))
        #expect(missing.access == .absent && missing.items.isEmpty)
        try FileManager.default.createDirectory(at: fx.root.appending(path: Self.devices), withIntermediateDirectories: true)
        let empty = try #require(await Self.scan(fx, tools: tools))
        #expect(empty.access == .readable && empty.items.isEmpty)
        #expect(tools.listings.withLock { $0 } == 0)
    }

    @Test func aFailingListingIsAnIssueNotAnEmptyResult() async throws {
        let fx = try Fixture()
        try fx.file("\(Self.devices)/\(Self.udidA)/data/x.bin", bytes: 8192)
        let result = try #require(await Self.scan(fx, tools: RowTools(rows: [:], listingFails: true)))
        #expect(result.access == .readable && result.items.isEmpty && result.issues.other == 1)
    }

    @Test func aRowWithoutAFolderAndAFolderWithoutARowAreNotItems() async throws {
        let fx = try Fixture()
        try fx.file("\(Self.devices)/\(Self.udidA)/data/x.bin", bytes: 8192)
        let result = try #require(await Self.scan(fx, tools: RowTools(rows: Self.unavailable([Self.udidB]))))
        #expect(result.access == .readable && result.items.isEmpty && result.refusedCount == 0)
    }

    @Test func folderNamesMatchUDIDsCaseInsensitively() async throws {
        let fx = try Fixture()
        try fx.file("\(Self.devices)/\(Self.udidA.lowercased())/data/x.bin", bytes: 8192)
        let result = try #require(await Self.scan(fx, tools: RowTools(rows: Self.unavailable([Self.udidA]))))
        #expect(result.items.count == 1 && result.items.first?.candidate.preferredDisposal == .tool(.simctlDelete(udids: [Self.udidA])))
    }

    @Test func aRunningSimulatorKeepsDevicesUnchecked() async throws {
        let fx = try Fixture()
        try fx.file("\(Self.devices)/\(Self.udidA)/data/x.bin", bytes: 8192)
        let result = try #require(await Self.scan(fx, tools: RowTools(rows: Self.unavailable([Self.udidA])), running: SimulatorRunning()))
        #expect(result.items.count == 1 && result.items.first?.isSmartSelected == false && result.items.first?.uncheckedReason == .ownerRunning)
    }

    @Test func runtimeImagesMatchByIdentifierAndAreNeverPreselected() async throws {
        let fx = try Fixture()
        try fx.file("\(Self.images)/\(Self.imageID).dmg", bytes: 8192)
        try fx.file("\(Self.images)/\(Self.udidB).dmg", bytes: 8192)   // a usable image: not listed
        try fx.file("\(Self.images)/images.plist", bytes: 80)
        try fx.file("\(Self.images)/Inbox/.keep", bytes: 1)
        let row = SimulatorDevice(id: Self.imageID, name: "iOS 17.5 (21F79)", runtime: Self.imageID, state: "unusable", isAvailable: false)
        let result = try #require(await Self.scan(fx, "simulatorRuntimes", tools: RowTools(rows: [.unusableRuntimes: [row]])))
        #expect(result.items.count == 1)
        let item = try #require(result.items.first)
        #expect(item.displayName == "iOS 17.5 (21F79)" && item.detail == nil && !item.isSmartSelected)
        #expect(item.candidate.preferredDisposal == .tool(.simctlRuntimeDelete(identifier: Self.imageID, dryRun: false)))
        #expect(item.allocatedBytes == 8192 && !item.candidate.needsAdmin && item.candidate.path.hasSuffix("\(Self.imageID).dmg"))
    }

    @Test func disposalRunsOneCommandPerRowAndTouchesNoPath() async throws {
        let fx = try Fixture()
        try fx.file("\(Self.devices)/\(Self.udidA)/data/x.bin", bytes: 16384)
        try fx.file("\(Self.devices)/\(Self.udidB)/data/y.bin", bytes: 8192)
        let tools = RowTools(rows: Self.unavailable([Self.udidA, Self.udidB]))
        let scanned = try #require(await Self.scan(fx, tools: tools))
        #expect(scanned.items.count == 2)
        let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: Self.catalog.rootCatalog))
        let engine = DisposalEngine(policy: policy, ignoreStore: InMemoryIgnoreStore(),
                                    log: JSONLDeletionLog(directory: fx.root.appending(path: "logs")), tools: tools)
        let plan = await engine.plan(scanned.items.map(\.candidate), module: .cleanup, settings: DisposalSettings())
        #expect(plan.items.count == 2)
        var results: [DisposalItemResult] = []
        for await event in engine.execute(plan) { if case .item(let r) = event { results.append(r) } }
        #expect(results.map(\.outcome) == [.removed, .removed])
        #expect(Set(tools.commands.withLock { $0 }) == [.simctlDelete(udids: [Self.udidA]), .simctlDelete(udids: [Self.udidB])])
        // The engine never unlinks a tool row itself: simctl does, and here the stub did nothing.
        #expect(FileManager.default.fileExists(atPath: fx.root.appending(path: "\(Self.devices)/\(Self.udidA)/data/x.bin").path(percentEncoded: false)))
    }

    @Test func helpersMapRowsToChildrenCommandsAndDetails() {
        let runtime = SimulatorDevice(id: Self.imageID, name: "iOS 17.5 (21F79)", runtime: Self.imageID, state: "unusable", isAvailable: false)
        #expect(JunkScanner.toolRow(forChild: "\(Self.imageID).dmg", listing: .unusableRuntimes, rows: [runtime])?.id == Self.imageID)
        #expect(JunkScanner.toolRow(forChild: "\(Self.imageID.lowercased()).dmg", listing: .unusableRuntimes, rows: [runtime]) != nil)
        #expect(JunkScanner.toolRow(forChild: Self.imageID, listing: .unusableRuntimes, rows: [runtime]) == nil)   // the folder form is not an image
        #expect(JunkScanner.toolRow(forChild: "images.plist", listing: .unusableRuntimes, rows: [runtime]) == nil)
        #expect(JunkScanner.toolRow(forChild: "x", listing: .localSnapshots, rows: [runtime]) == nil)
        #expect(JunkScanner.toolCommand(template: .tool(.simctlRuntimeDelete(identifier: "", dryRun: false)), row: runtime)
                == .tool(.simctlRuntimeDelete(identifier: Self.imageID, dryRun: false)))
        let sim = SimulatorDevice(id: Self.udidA, name: "iPhone 15", runtime: Self.simRuntime, state: "Shutdown", isAvailable: false)
        #expect(JunkScanner.toolDetail(listing: .unavailableSimulators, row: sim) == "iOS 17.5")
        #expect(JunkScanner.toolDetail(listing: .unusableRuntimes, row: runtime) == nil)
        #expect(JunkScanner.allowsOtherOwner(.unusableRuntimes) && !JunkScanner.allowsOtherOwner(.unavailableSimulators))
    }
}
