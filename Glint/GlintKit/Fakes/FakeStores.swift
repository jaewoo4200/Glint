// GlintFakes · stores: the ignore list and JSON documents, in memory.
//
// Public API:
//   FakeIgnoreStore(world:)                      IgnoreListStoring over FakeWorld.ignoreRules (disposal re-reads
//                                                the same rules per batch). `.ignoreListUnavailable` makes every
//                                                throwing call except `reset()` throw (the fail-closed state);
//                                                `reset()` empties the list and clears that state.
//   FakeDocumentStore<Value>(url:initial:defaultValue:world:)   DocumentStoring kept in memory, with the live
//                                                contract: `.corruptDocuments` (the file does not decode) makes
//                                                `load` set the value aside and return the default;
//                                                `.documentsUnreadable` (an I/O failure) makes `load` and `save`
//                                                throw `.corruptStore(path:)`.
import Foundation
import GlintCore
import Synchronization

public struct FakeIgnoreStore: IgnoreListStoring {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    static func path(_ world: FakeWorld) -> String { world.sample.supportDirectory + "/ignore-list.json" }

    private func checkAvailable() throws(GlintError) {
        if world.has(.ignoreListUnavailable) { throw GlintError.ignoreListUnavailable(path: Self.path(world)) }
    }

    public func load() async throws(GlintError) -> IgnoreMatcher {
        try checkAvailable()
        return world.ignoreMatcher
    }

    /// Dedupes on target: a rule whose target is already listed is a no-op.
    public func add(_ rules: [IgnoreRule]) async throws(GlintError) {
        try checkAvailable()
        var current = world.ignoreRules
        for rule in rules where !current.contains(where: { $0.target == rule.target }) { current.append(rule) }
        world.setIgnoreRules(current)
    }

    public func remove(ids: Set<UUID>) async throws(GlintError) {
        try checkAvailable()
        world.setIgnoreRules(world.ignoreRules.filter { !ids.contains($0.id) })
    }

    public func removeAll(addedFrom module: Module) async throws(GlintError) {
        try checkAvailable()
        world.setIgnoreRules(world.ignoreRules.filter { $0.addedFrom != module })
    }

    /// Starts over with an empty list and leaves the unavailable state (turns `.ignoreListUnavailable` off).
    public func reset() async throws(GlintError) {
        world.setFailures(world.failures.subtracting(.ignoreListUnavailable))
        world.setIgnoreRules([])
    }

    /// Path rules whose target is not in the tree (never existed, or a fake disposal removed it).
    public func missingTargets() async -> Set<UUID> {
        Set(world.ignoreRules.compactMap { rule in
            guard case .path(let path) = rule.target else { return nil }
            return world.item(at: path) == nil ? rule.id : nil
        })
    }
}

public final class FakeDocumentStore<Value: Codable & Sendable>: DocumentStoring, Sendable {
    public let url: URL
    public let defaultValue: Value
    private let world: FakeWorld
    private let state: Mutex<(value: Value, keptCorrupt: Int)>

    public init(url: URL, initial: Value, defaultValue: Value, world: FakeWorld) {
        self.url = url
        self.defaultValue = defaultValue
        self.world = world
        state = Mutex((initial, 0))
    }

    /// How many times a load found the document undecodable and kept it aside (*.corrupt-<ts> in the live store).
    public var keptCorruptCopies: Int { state.withLock { $0.keptCorrupt } }

    public func load() async throws(GlintError) -> Value {
        if world.has(.documentsUnreadable) { throw GlintError.corruptStore(path: url.path(percentEncoded: false)) }
        let fallback = defaultValue
        return state.withLock { s in
            if world.has(.corruptDocuments) {
                s.value = fallback
                s.keptCorrupt += 1
            }
            return s.value
        }
    }

    public func save(_ newValue: Value) async throws(GlintError) {
        if world.has(.documentsUnreadable) { throw GlintError.corruptStore(path: url.path(percentEncoded: false)) }
        state.withLock { $0.value = newValue }
    }
}
