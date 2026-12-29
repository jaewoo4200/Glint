import Foundation
import GlintCore
@testable import GlintFakes
import Testing

/// One stream-returning requirement, type-erased so every stream runs through the same checks.
struct StreamCase: Sendable, CustomTestStringConvertible {
    let name: String
    let drain: @Sendable (Services, FakeWorld) async throws -> (count: Int, endsWithCompletion: Bool)
    let cancel: @Sendable (Services, FakeWorld) async throws -> (latency: Duration, wasRunning: Bool, events: Int)

    var testDescription: String { name }

    static func make<Event: Sendable>(_ name: String, of _: Event.Type, completion: @escaping @Sendable (Event) -> Bool,
                                      _ build: @escaping @Sendable (Services, FakeWorld) async throws -> AsyncStream<Event>)
        -> StreamCase {
        StreamCase(
            name: name,
            drain: { services, world in
                let events = try await collect(try await build(services, world), name)
                return (events.count, events.last.map(completion) ?? false)
            },
            cancel: { services, world in try await cancellationLatency(try await build(services, world), world: world) })
    }

    /// Every finite stream of the service set.
    static let finite: [StreamCase] = [
        make("junk.scan", of: JunkScanEvent.self, completion: { $0.isFinished }) { services, world in
            services.junk.scan(Fixture.junkRequest(world))
        },
        make("disk.scan", of: DiskScanEvent.self, completion: { $0.isFinished }) { services, world in
            services.disk.scan(Fixture.startupScan(world))
        },
        make("disposal.execute", of: DisposalEvent.self, completion: { $0.isFinished }) { services, world in
            let candidates = Fixture.junk(world, categories: ["userCaches", "xcodeDerivedData", "devNode"])
                .categories.flatMap(\.items).filter(\.isSmartSelected).map(\.candidate)
            let plan = await services.disposal.plan(candidates, module: .cleanup, settings: DisposalSettings())
            return services.disposal.execute(plan)
        },
        make("clutter.scan", of: ClutterEvent.self, completion: { $0.isFinished }) { services, world in
            services.clutter.scan(ClutterRequest(ignore: world.ignoreMatcher))
        },
    ]
}

extension JunkScanEvent { var isFinished: Bool { if case .finished = self { true } else { false } } }
extension DiskScanEvent { var isFinished: Bool { if case .finished = self { true } else { false } } }
extension DisposalEvent { var isFinished: Bool { if case .finished = self { true } else { false } } }
extension ClutterEvent { var isFinished: Bool { if case .finished = self { true } else { false } } }

@Suite("Fake streams")
struct FakeStreamTests {
    @Test("every stream finishes in .instant mode with its completion event last", arguments: StreamCase.finite)
    func finishesInstantly(_ stream: StreamCase) async throws {
        let world = FakeWorld()
        let (count, endsWithCompletion) = try await stream.drain(.fake(timing: .instant, world: world), world)
        #expect(endsWithCompletion, "\(stream.name) ended without its completion event (\(count) events)")
        #expect(count > 1)
        #expect(world.activeStreamCount == 0, "\(stream.name) left a producer running")
    }

    /// The streams pause 5 s per event: a producer that waited for its pause to end would need seconds, one that
    /// stops at once needs only scheduling time.
    @Test("cancelling a stream mid-pause stops its producer at once", arguments: StreamCase.finite)
    func cancelsPromptly(_ stream: StreamCase) async throws {
        let world = FakeWorld()
        let (latency, wasRunning, _) = try await stream.cancel(.fake(timing: .paced(.seconds(5)), world: world), world)
        #expect(wasRunning, "\(stream.name) had already finished before the cancel")
        #expect(latency < .seconds(1), "\(stream.name) took \(latency) to stop")
        #expect(world.activeStreamCount == 0)
    }

    @Test("the volume monitor stays open until cancelled, then unregisters")
    func monitorCancels() async throws {
        let world = FakeWorld()
        let (latency, wasRunning, events) = try await cancellationLatency(FakeVolumes(world: world).changes(),
                                                                          world: world)
        #expect(wasRunning && events == 0)
        #expect(latency < .seconds(1))
        #expect(world.activeStreamCount == 0)
    }

    @Test("junk scan: categoryStarted → progress → categoryFinished per category, then finished")
    func junkEventOrder() async throws {
        let world = FakeWorld()
        let request = Fixture.junkRequest(world, categories: ["userLogs", "userCaches", "xctestDevices"])
        let events = try await collect(FakeJunkScanner(world: world).scan(request))
        var open: String?
        var finishedIDs: [String] = []
        for (index, event) in events.enumerated() {
            switch event {
            case .categoryStarted(let id):
                #expect(open == nil)
                open = id
            case .progress(let p):
                #expect(p.category == open)
            case .categoryFinished(let r):
                #expect(r.id == open)
                finishedIDs.append(r.id)
                open = nil
            case .finished(let result):
                #expect(index == events.count - 1)
                #expect(result.categories.map(\.id) == finishedIDs)
                #expect(!result.cancelled && result.finishedAt > result.startedAt)
            }
        }
        // Catalog order, not request order; a category with nothing found still reports one progress.
        #expect(finishedIDs == ["userCaches", "userLogs", "xctestDevices"])
        let empty = events.filter { if case .progress(let p) = $0 { p.category == "xctestDevices" } else { false } }
        #expect(empty.count == 1)
    }

    @Test("progress counts grow to the category's totals")
    func junkProgressCounts() async throws {
        let world = FakeWorld()
        let events = try await collect(FakeJunkScanner(world: world).scan(Fixture.junkRequest(world,
                                                                                              categories: ["userCaches"])))
        let progress = events.compactMap { if case .progress(let p) = $0 { p } else { nil } }
        let finished = try #require(events.compactMap { if case .categoryFinished(let r) = $0 { r } else { nil } }.first)
        #expect(progress.map(\.itemsFound) == Array(1...finished.items.count))
        #expect(progress.last?.bytesFound == finished.totalBytes)
    }

    @Test("disk scan: progress only, then the tree")
    func diskEventOrder() async throws {
        let world = FakeWorld()
        let events = try await collect(FakeDiskScanner(world: world).scan(Fixture.startupScan(world)))
        guard case .finished(let tree) = events.last else { Issue.record("no tree"); return }
        let progress = events.dropLast().compactMap { if case .progress(let p) = $0 { p } else { nil } }
        #expect(progress.count == events.count - 1 && !progress.isEmpty)
        #expect(progress.map(\.allocatedBytes) == progress.map(\.allocatedBytes).sorted())
        #expect((progress.last?.allocatedBytes ?? 0) < tree.nodes[Int(tree.root)].allocatedBytes)
    }

    @Test("disposal: started, then item + progress per item, then finished")
    func disposalEventOrder() async throws {
        let world = FakeWorld()
        let candidates = try Fixture.candidates(world, "userLogs", ["zoom.us", "Docker Desktop", "CoreSimulator"])
        let (_, events) = try await Fixture.run(world, candidates)
        guard case .started(let total) = events.first else { Issue.record("no started"); return }
        #expect(total == 3)
        let middle = events.dropFirst().dropLast()
        #expect(middle.count == 6)
        for (index, event) in middle.enumerated() {
            if index.isMultiple(of: 2) {
                guard case .item = event else { Issue.record("expected item at \(index)"); continue }
            } else {
                guard case .progress(let p) = event else { Issue.record("expected progress at \(index)"); continue }
                #expect(p.completed == index / 2 + 1 && p.total == 3)
            }
        }
        let report = try Fixture.report(events)
        #expect(report.results.count == 3 && report.results.allSatisfy { $0.outcome == .removed })
    }

    @Test("paced timing really pauses between events")
    func pacedTimingPauses() async throws {
        let world = FakeWorld()
        let clock = ContinuousClock()
        let start = clock.now
        _ = try await collect(FakeDiskScanner(world: world, timing: .paced(.milliseconds(5))).scan(Fixture.startupScan(world)))
        #expect(clock.now - start >= .milliseconds(90))   // 10 progress events × weight 2 × 5 ms
    }

    @Test("an empty plan still reports started and finished")
    func emptyPlan() async throws {
        let world = FakeWorld()
        let (_, events) = try await Fixture.run(world, [])
        #expect(events.count == 2)
        guard case .started(0) = events.first, case .finished(let report) = events.last else {
            Issue.record("unexpected events \(events)")
            return
        }
        #expect(report.results.isEmpty && report.freedBytes == 0)
    }
}
