// GlintFakes · the fake behind 설정 › 일반 › Glint 제거.
//
// Public API:
//   FakeSelfRemover(world:keys:bundlePath:failing:)   SelfRemoving over the world. The plan reads the helper state
//                                   (`world.helperStatus`), the stored assistant keys (`keys`), and the allow-listed
//                                   locations of the sample home that exist in the world (sizes from the world);
//                                   `bundlePath` defaults to the sample's /Applications/Glint.app (a path with
//                                   /Build/Products/ is skipped as a development build). `execute` unregisters the
//                                   helper, removes the keys, withdraws the delivered notices, moves the items into
//                                   ~/.Trash of the world, and fails the kinds in `failing` (nothing moves for them).
//                                   It never ends the process: `quitCount` and `preferencesClearCount` count the
//                                   requests instead.
import Foundation
import GlintCore
import Synchronization

public final class FakeSelfRemover: SelfRemoving {
    let world: FakeWorld
    let keys: any AssistantKeyStoring
    let paths: SelfRemovalPaths
    let failing: Set<SelfRemovalItemKind>
    private let counters = Mutex((quit: 0, preferences: 0))

    public init(world: FakeWorld, keys: any AssistantKeyStoring = FakeAssistantKeys(),
                bundlePath: String = "/Applications/Glint.app", failing: Set<SelfRemovalItemKind> = []) {
        self.world = world
        self.keys = keys
        self.failing = failing
        paths = SelfRemovalPaths(bundleID: AppPaths.bundleID, homePath: world.sample.home, bundlePath: bundlePath)
    }

    public var quitCount: Int { counters.withLock { $0.quit } }
    public var preferencesClearCount: Int { counters.withLock { $0.preferences } }

    public func plan(options: SelfRemovalOptions) async -> SelfRemovalPlan {
        let helper = world.helperStatus
        var stored: [AssistantProvider] = []
        for provider in AssistantProvider.allCases where (try? await keys.contains(provider)) ?? true {
            stored.append(provider)
        }
        let found = SelfRemovalItemKind.dataKinds.compactMap(item)
        let skip = paths.bundleSkip
        let bundle = skip == nil ? item(.appBundle) : nil
        return SelfRemovalPlan(options: options, unregistersHelper: helper == .enabled || helper == .requiresApproval,
                               assistantKeys: stored,
                               dataItems: options.removeSettingsAndHistory ? found : [],
                               keptItems: options.removeSettingsAndHistory ? [] : found,
                               appBundle: bundle, bundleSkip: skip ?? (bundle == nil ? .vanished : nil), refusals: [:])
    }

    private func item(_ kind: SelfRemovalItemKind) -> SelfRemovalItem? {
        let path = paths.path(for: kind)
        guard let sample = world.item(at: path) else { return nil }
        let fingerprint = Fingerprint(fsid: 1, inode: sample.inode, fileType: 0, allocatedBytes: sample.bytes,
                                      mtimeNanoseconds: 0, linkCount: 1, ownerUID: sample.ownerUID, flags: 0,
                                      birthtimeNanoseconds: 0)
        return SelfRemovalItem(kind: kind, path: path, bytes: world.size(of: path)?.bytes ?? sample.bytes,
                               fingerprint: fingerprint)
    }

    public func execute(_ plan: SelfRemovalPlan) -> AsyncStream<SelfRemovalEvent> {
        AsyncStream { continuation in
            let task = Task {
                let report = await run(plan) { continuation.yield($0) }
                continuation.yield(.finished(report))
                if report.quits { counters.withLock { $0.quit += 1 } }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ plan: SelfRemovalPlan, emit: (SelfRemovalEvent) -> Void) async -> SelfRemovalReport {
        var results: [SelfRemovalResult] = []
        func record(_ result: SelfRemovalResult) {
            results.append(result)
            emit(.result(result))
        }
        emit(.step(.helper))
        if plan.unregistersHelper {
            world.setHelperStatus(.notRegistered)
            record(SelfRemovalResult(subject: .helper, outcome: .done(trashedPath: nil)))
        }
        emit(.step(.assistantKeys))
        for provider in plan.assistantKeys {
            try? await keys.remove(provider)
            record(SelfRemovalResult(subject: .assistantKey(provider), outcome: .done(trashedPath: nil)))
        }
        emit(.step(.notices))
        for kind in UserNoticeKind.allCases { world.withdrawNotice(kind) }
        record(SelfRemovalResult(subject: .notices, outcome: .done(trashedPath: nil)))
        emit(.step(.data))
        // The live order: the files move first, then the preferences domain is cleared.
        for item in plan.dataItems { record(move(item)) }
        if plan.options.removeSettingsAndHistory {
            counters.withLock { $0.preferences += 1 }
            record(SelfRemovalResult(subject: .preferencesDomain, outcome: .done(trashedPath: nil)))
        }
        emit(.step(.appBundle))
        if let bundle = plan.appBundle {
            record(move(bundle))
        } else if let skip = plan.bundleSkip {
            record(SelfRemovalResult(subject: .item(.appBundle), path: paths.bundlePath, outcome: .skipped(skip)))
        }
        var report = SelfRemovalReport(results: results, quits: false)
        report.quits = !report.hasFailures
        if report.quits { emit(.step(.quit)) }
        return report
    }

    private func move(_ item: SelfRemovalItem) -> SelfRemovalResult {
        func result(_ outcome: SelfRemovalResult.Outcome) -> SelfRemovalResult {
            SelfRemovalResult(subject: .item(item.kind), path: item.path, outcome: outcome)
        }
        guard paths.kind(of: item.path) == item.kind else { return result(.failed(.refused(.outsideAllowList))) }
        if failing.contains(item.kind) { return result(.failed(.trash("fake failure"))) }
        guard world.item(at: item.path) != nil else { return result(.skipped(.vanished)) }
        return result(.done(trashedPath: world.moveToTrash(item.path)))
    }
}
