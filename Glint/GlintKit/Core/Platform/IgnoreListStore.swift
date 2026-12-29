// GlintCore platform · IgnoreListStore: the live IgnoreListStoring, one JSON file (AppPaths.ignoreList).
//
// Fails closed. A file that exists but cannot be read or decoded throws .ignoreListUnavailable from load AND from
// every mutation, and stays exactly where it is (a copy is kept as <name>.corrupt-<timestamp>), so the next load
// fails the same way: items the user excluded never become deletable because a file went bad. Only `reset()`
// replaces it. A missing file is an empty list.
import Darwin
import Foundation

public actor IgnoreListStore: IgnoreListStoring {
    /// On-disk shape. `version` lets a later format migrate instead of failing closed.
    struct File: Codable {
        var version: Int
        var rules: [IgnoreRule]
    }

    static let currentVersion = 1

    public nonisolated let url: URL
    private let now: @Sendable () -> Date

    public init(url: URL = AppPaths.ignoreList, now: @escaping @Sendable () -> Date = { Date() }) {
        self.url = url
        self.now = now
    }

    private var path: String { url.path(percentEncoded: false) }

    // MARK: IgnoreListStoring

    public func load() async throws(GlintError) -> IgnoreMatcher {
        IgnoreMatcher(rules: try readRules(), loadedAt: now())
    }

    public func add(_ rules: [IgnoreRule]) async throws(GlintError) {
        var current = try readRules()
        var keys = Set(current.map { Self.dedupeKey($0.target) })
        var changed = false
        for rule in rules where keys.insert(Self.dedupeKey(rule.target)).inserted {
            current.append(rule)
            changed = true
        }
        if changed { try write(current) }
    }

    public func remove(ids: Set<UUID>) async throws(GlintError) {
        let current = try readRules()
        let kept = current.filter { !ids.contains($0.id) }
        if kept.count != current.count { try write(kept) }
    }

    public func removeAll(addedFrom module: Module) async throws(GlintError) {
        let current = try readRules()
        let kept = current.filter { $0.addedFrom != module }
        if kept.count != current.count { try write(kept) }
    }

    /// Path rules whose target is gone (lstat ENOENT / ENOTDIR). Nothing when the list cannot be loaded.
    public func missingTargets() async -> Set<UUID> {
        guard let rules = try? readRules() else { return [] }
        var missing = Set<UUID>()
        var st = stat()
        for rule in rules {
            guard case .path(let key) = rule.target else { continue }
            if lstat(key, &st) != 0, errno == ENOENT || errno == ENOTDIR { missing.insert(rule.id) }
        }
        return missing
    }

    // MARK: Recovery (not on the protocol yet)

    /// The user chose "clear the list" on the unavailable banner: keep a copy of whatever is there (if it does not
    /// decode), then write an empty list.
    public func reset() async throws(GlintError) {
        if let data = try? StoreFile.read(url), (try? decode(data)) == nil {
            _ = StoreFile.keepCopy(of: data, for: url)
        }
        try write([])
    }

    // MARK: File

    private func readRules() throws(GlintError) -> [IgnoreRule] {
        let data: Data?
        do {
            data = try StoreFile.read(url)
        } catch {
            Log.store.error("ignore list unreadable: \(String(describing: error), privacy: .private)")
            throw GlintError.ignoreListUnavailable(path: path)
        }
        guard let data else { return [] }
        do {
            return try decode(data)
        } catch {
            let copy = StoreFile.keepCopy(of: data, for: url)
            Log.store.error("ignore list did not decode; kept a copy at \(copy?.lastPathComponent ?? "nothing", privacy: .private); disposal disabled until restored or reset")
            throw GlintError.ignoreListUnavailable(path: path)
        }
    }

    private func decode(_ data: Data) throws -> [IgnoreRule] {
        let file = try StoreFile.decoder.decode(File.self, from: data)
        guard file.version <= Self.currentVersion else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unknown version \(file.version)"))
        }
        return file.rules
    }

    private func write(_ rules: [IgnoreRule]) throws(GlintError) {
        let data: Data
        do {
            data = try StoreFile.encoder.encode(File(version: Self.currentVersion, rules: rules))
        } catch {
            throw GlintError.ignoreListUnavailable(path: path)
        }
        try StoreFile.writeAtomically(data, to: url)
    }

    /// Two rules with the same key ignore the same thing. Paths and bundle IDs compare case-folded (as
    /// IgnoreMatcher does); name patterns are case-insensitive too.
    static func dedupeKey(_ target: IgnoreTarget) -> String {
        switch target {
        case .path(let key): "path:" + key.lowercased()
        case .bundleID(let id): "bundle:" + id.lowercased()
        case .category(let id): "category:" + id
        case .namePattern(let p): "name:\(p.kind.rawValue):" + p.value.lowercased()
        }
    }
}
