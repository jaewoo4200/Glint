// GlintCore model · Persistence: Application Support paths and JSON documents.
import Foundation

public enum AppPaths {
    public static let bundleID = "com.jaewoolee.Glint"
    /// ~/Library/Application Support/com.jaewoolee.Glint (hard-denied for every disposal path).
    public static var supportDirectory: URL {
        URL.applicationSupportDirectory.appending(path: bundleID, directoryHint: .isDirectory)
    }
    public static var ignoreList: URL { supportDirectory.appending(path: "ignore-list.json") }
    public static var lastScans: URL { supportDirectory.appending(path: "last-scans.json") }
    public static var appCatalogCache: URL { supportDirectory.appending(path: "app-catalog-cache.json") }
    public static var deletionLogDirectory: URL {
        supportDirectory.appending(path: "Logs", directoryHint: .isDirectory)
    }
    public static func deletionLog(year: Int, month: Int) -> URL {
        deletionLogDirectory.appending(path: String(format: "deletions-%04d-%02d.jsonl", year, month))
    }
}

/// Atomic JSON file. Contract: `load` returns the default for a missing file; a file that exists but does not
/// decode is moved aside as *.corrupt-<ts> and the default is returned (never thrown). `GlintError.corruptStore`
/// is reserved for I/O failures (the file could not be read or moved aside), so the UI can show one banner.
/// Not used for the ignore list, which fails closed (IgnoreListStoring.load).
public protocol DocumentStoring<Value>: Sendable {
    associatedtype Value: Codable & Sendable
    var url: URL { get }
    func load() async throws(GlintError) -> Value
    func save(_ value: Value) async throws(GlintError)
}

/// last-scans.json: "welcome back" line and menu bar.
public struct ModuleScanSummary: Codable, Sendable, Hashable {
    public var module: Module
    public var finishedAt: Date
    public var totalBytes: ByteCount
    public var itemCount: Int

    public init(module: Module, finishedAt: Date, totalBytes: ByteCount, itemCount: Int) {
        self.module = module
        self.finishedAt = finishedAt
        self.totalBytes = totalBytes
        self.itemCount = itemCount
    }
}
