// GlintCore model · Ignore: the exclusion list.
import Foundation

public enum IgnoreTarget: Codable, Sendable, Hashable {
    case path(LocationKey)
    case bundleID(BundleID)
    case category(String)
    case namePattern(NamePattern)
}

public struct IgnoreRule: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var addedFrom: Module
    public var target: IgnoreTarget
    public var addedAt: Date
    public var note: String?

    public init(id: UUID = UUID(), addedFrom: Module, target: IgnoreTarget, addedAt: Date = Date(), note: String? = nil) {
        self.id = id
        self.addedFrom = addedFrom
        self.target = target
        self.addedAt = addedAt
        self.note = note
    }
}

/// Rules handed to scans and reloaded by Disposing.execute per batch. No default init: an "empty" matcher
/// must come from a successful load, never from a scan that started before the store loaded.
public struct IgnoreMatcher: Sendable, Hashable {
    public let rules: [IgnoreRule]
    public let loadedAt: Date
    private let foldedPaths: [String]
    private let foldedBundleIDs: Set<String>
    private let categories: Set<String>
    private let patterns: [NamePattern]

    public init(rules: [IgnoreRule], loadedAt: Date) {
        self.rules = rules
        self.loadedAt = loadedAt
        foldedPaths = rules.compactMap { if case .path(let p) = $0.target { p.lowercased() } else { nil } }
        foldedBundleIDs = Set(rules.compactMap { if case .bundleID(let b) = $0.target { b.lowercased() } else { nil } })
        categories = Set(rules.compactMap { if case .category(let c) = $0.target { c } else { nil } })
        patterns = rules.compactMap { if case .namePattern(let p) = $0.target { p } else { nil } }
    }

    /// An empty matcher for callers that have genuinely loaded nothing (tests, fakes). Named so a grep finds it.
    public static func empty(loadedAt: Date = Date()) -> IgnoreMatcher { IgnoreMatcher(rules: [], loadedAt: loadedAt) }

    /// The key itself or an ancestor is ignored (component-wise, case-folded).
    public func isIgnored(path key: LocationKey) -> Bool {
        let k = key.lowercased()
        if foldedPaths.contains(where: { k == $0 || k.hasPrefix($0 + "/") }) { return true }
        if let leaf = key.split(separator: "/").last, patterns.matches(String(leaf)) { return true }
        return false
    }

    /// Descendant check: an ignored path lies beneath `key` (deleting key would delete it).
    public func ignoredDescendant(of key: LocationKey) -> String? {
        let k = key.lowercased() + "/"
        return foldedPaths.first { $0.hasPrefix(k) }
    }

    public func isIgnored(bundleID: BundleID) -> Bool { foldedBundleIDs.contains(bundleID.lowercased()) }
    public func isIgnored(category: String) -> Bool { categories.contains(category) }
}

public protocol IgnoreListStoring: Sendable {
    /// Fail closed: a file that exists but does not decode throws .ignoreListUnavailable (kept as *.corrupt-<ts>);
    /// the app disables every dispose button and shows a banner until the user restores or clears the list.
    func load() async throws(GlintError) -> IgnoreMatcher
    /// Dedupes on target (an already-ignored item is a no-op).
    func add(_ rules: [IgnoreRule]) async throws(GlintError)
    func remove(ids: Set<UUID>) async throws(GlintError)
    func removeAll(addedFrom: Module) async throws(GlintError)
    /// Path rules whose target no longer exists (lstat ENOENT) so the user can drop them.
    func missingTargets() async -> Set<UUID>
    /// The only way out of `.ignoreListUnavailable`: start over with an empty list (the corrupt file is kept aside).
    func reset() async throws(GlintError)
}
