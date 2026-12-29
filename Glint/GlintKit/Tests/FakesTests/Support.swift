import Foundation
import GlintCore
@testable import GlintFakes
import Testing

struct StreamTimedOut: Error, CustomStringConvertible {
    let label: String
    var description: String { "stream \(label) did not finish in time" }
}

/// Every event of `stream`, or `StreamTimedOut` if it has not finished within `timeout` (a hang fails the test
/// instead of blocking the run).
func collect<Event: Sendable>(_ stream: AsyncStream<Event>, _ label: String = "",
                              timeout: Duration = .seconds(10)) async throws -> [Event] {
    try await withThrowingTaskGroup(of: [Event]?.self) { group in
        group.addTask {
            var events: [Event] = []
            for await event in stream { events.append(event) }
            return events
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            return nil
        }
        let first = try await group.next() ?? nil
        group.cancelAll()
        guard let events = first else { throw StreamTimedOut(label: label) }
        return events
    }
}

/// The first `count` events of a stream that does not finish on its own (monitors), then stops listening.
func take<Event: Sendable>(_ count: Int, from stream: AsyncStream<Event>,
                           timeout: Duration = .seconds(5)) async throws -> [Event] {
    try await withThrowingTaskGroup(of: [Event]?.self) { group in
        group.addTask {
            var events: [Event] = []
            for await event in stream {
                events.append(event)
                if events.count == count { break }
            }
            return events
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            return nil
        }
        let first = try await group.next() ?? nil
        group.cancelAll()
        guard let events = first else { throw StreamTimedOut(label: "take \(count)") }
        return events
    }
}

/// Consumes `stream` in a task, lets it run for `delay`, cancels the task and measures how long it takes until the
/// consumer returned and every producer of `world` stopped.
func cancellationLatency<Event: Sendable>(_ stream: AsyncStream<Event>, world: FakeWorld,
                                          delay: Duration = .milliseconds(50))
    async throws -> (latency: Duration, wasRunning: Bool, events: Int) {
    let consumer = Task {
        var count = 0
        for await _ in stream { count += 1 }
        return count
    }
    try await Task.sleep(for: delay)
    let wasRunning = world.activeStreamCount > 0
    let clock = ContinuousClock()
    let start = clock.now
    consumer.cancel()
    let events = await consumer.value
    while world.activeStreamCount > 0, clock.now - start < .seconds(3) {
        try await Task.sleep(for: .milliseconds(1))
    }
    return (clock.now - start, wasRunning, events)
}

/// Shorthands over the instant fakes.
enum Fixture {
    static let sample = SampleData.standard

    static func path(_ p: String) -> String { sample.path(p) }

    static func url(_ p: String) -> URL { URL(filePath: path(p)) }

    static func junkRequest(_ world: FakeWorld, categories: [String]? = nil, includeTrash: Bool = false,
                            fullDiskAccess: FullDiskAccessStatus = .granted) -> JunkScanRequest {
        JunkScanRequest(categories: categories ?? world.sample.catalog.map(\.id), ignore: world.ignoreMatcher,
                        fullDiskAccess: fullDiskAccess, includeTrashInRecommended: includeTrash)
    }

    static func junk(_ world: FakeWorld, categories: [String]? = nil, includeTrash: Bool = false) -> JunkScanResult {
        FakeJunkScanner(world: world).result(for: junkRequest(world, categories: categories, includeTrash: includeTrash))
    }

    static func category(_ result: JunkScanResult, _ id: String) throws -> JunkCategoryResult {
        try #require(result.categories.first { $0.id == id }, "category \(id)")
    }

    static func item(_ result: JunkScanResult, _ category: String, _ name: String) -> JunkItem? {
        result.categories.first { $0.id == category }?.items.first { $0.displayName == name }
    }

    static func startupScan(_ world: FakeWorld, fullDiskAccess: FullDiskAccessStatus = .granted,
                            topFiles: Int = 32) -> ScanRequest {
        ScanRequest(root: .startupDisk, topFilesPerDirectory: topFiles, fullDiskAccess: fullDiskAccess,
                    ignore: world.ignoreMatcher, deny: [])
    }

    static func folderScan(_ world: FakeWorld, _ p: String, fullDiskAccess: FullDiskAccessStatus = .granted,
                           topFiles: Int = 32) -> ScanRequest {
        ScanRequest(root: .folder(URL(filePath: path(p), directoryHint: .isDirectory)), topFilesPerDirectory: topFiles,
                    fullDiskAccess: fullDiskAccess, ignore: world.ignoreMatcher, deny: [])
    }

    static func tree(_ world: FakeWorld, _ request: ScanRequest? = nil) -> FileTree {
        FakeDiskScanner(world: world).tree(for: request ?? startupScan(world))
    }

    /// What SpaceMapStore does after scanTargets(): register the volumes so volume roots resolve.
    static func registerVolumes(_ world: FakeWorld) async {
        await FakeSafetyPolicy(world: world).updateVolumes(await FakeVolumes(world: world).scanTargets())
    }

    static func homeRoot(_ world: FakeWorld) throws -> AllowedRoot {
        try FakeSafetyPolicy(world: world).makeRoot(.diskMapHome).get()
    }

    /// The node at an absolute path, walking names from the root.
    static func node(_ tree: FileTree, _ p: String) -> FileTree.NodeID? {
        let target = FakePath.components(path(p))
        var current = tree.root
        for name in target.dropFirst(FakePath.components(tree.rootPath).count) {
            guard let next = tree.children(current).first(where: { tree.name($0) == name && tree.synthetic[$0] == nil })
            else { return nil }
            current = next
        }
        return current
    }

    static func bytes(_ tree: FileTree, _ id: FileTree.NodeID) -> ByteCount { tree.nodes[Int(id)].allocatedBytes }

    /// Admitted junk candidates with these display names (in that order).
    static func candidates(_ world: FakeWorld, _ category: String, _ names: [String],
                           includeTrash: Bool = false) throws -> [Candidate] {
        let result = junk(world, categories: [category], includeTrash: includeTrash)
        return try names.map { name in try #require(item(result, category, name), "\(category)/\(name)").candidate }
    }

    static func run(_ world: FakeWorld, _ candidates: [Candidate], module: Module = .cleanup,
                    alwaysTrash: Bool = false) async throws -> (plan: DisposalPlan, events: [DisposalEvent]) {
        let disposal = FakeDisposal(world: world)
        let plan = await disposal.plan(candidates, module: module, settings: DisposalSettings(alwaysTrash: alwaysTrash))
        return (plan, try await collect(disposal.execute(plan), "disposal"))
    }

    static func report(_ events: [DisposalEvent]) throws -> DisposalReport {
        guard case .finished(let report) = events.last else { throw StreamTimedOut(label: "no finished report") }
        return report
    }
}
