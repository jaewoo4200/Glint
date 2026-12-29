import Foundation
import GlintCore

/// A temporary directory tree for engine tests. Removed when the fixture is deinitialised.
final class Fixture: @unchecked Sendable {
    let root: URL

    init(name: String = #function) throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "GlintTests", directoryHint: .isDirectory)
            .appending(path: "\(name.filter(\.isLetter))-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// Canonical (F_GETPATH style) root path: /private/var/... on the boot volume.
    var canonicalRoot: String { EngineEnvironment.normalized(root.path(percentEncoded: false)) }

    @discardableResult
    func dir(_ relative: String) throws -> URL {
        let url = root.appending(path: relative, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func file(_ relative: String, bytes: Int = 1024, fill: UInt8 = 0x41) throws -> URL {
        let url = root.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: fill, count: bytes).write(to: url)
        return url
    }

    func symlink(_ relative: String, to target: String) throws {
        let url = root.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path(percentEncoded: false), withDestinationPath: target)
    }

    func hardlink(_ relative: String, to existing: String) throws {
        try FileManager.default.linkItem(at: root.appending(path: existing), to: root.appending(path: relative))
    }

    func exists(_ relative: String) -> Bool {
        var st = stat()
        return lstat(root.appending(path: relative).path(percentEncoded: false), &st) == 0
    }

    func environment() -> EngineEnvironment { .fixture(root: root) }
}
