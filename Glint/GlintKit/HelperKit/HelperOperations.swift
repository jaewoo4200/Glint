// GlintHelperKit · HelperOperations: what the daemon does once HelperRules has said yes.
//
// Every path that crosses a folder someone other than root can write (the user's Trash, /Applications, the sticky
// /Library/Caches) is resolved once: the folder is opened without following a link, checked through the descriptor,
// and the work below it goes through HelperTree's descriptor-relative calls. The lstat probes the rules use are a
// first look; what is acted on is checked again through a descriptor (review 2026-11-14).
// `root` prefixes every path for tests (a fixture stands in for "/"); the daemon passes "".
import Darwin
import Foundation

public struct HelperOperations: Sendable {
    public var root: String
    public var run: @Sendable (_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String)
    /// The account whose files `restore` puts back into root's folders: root. Tests pass their own uid.
    public var systemOwner: UInt32

    public init(root: String = "", run: @escaping @Sendable (String, [String]) -> (status: Int32, stderr: String) = HelperOperations.runProcess,
                systemOwner: UInt32 = 0) {
        self.root = root
        self.run = run
        self.systemOwner = systemOwner
    }

    /// How many entries a listing sizes per directory, and a removal sizes before it unlinks.
    static let listSizingBudget = 200_000
    static let removeSizingBudget = 500_000

    func real(_ path: String) -> String { root + HelperRules.normalized(path) }

    public static func runProcess(_ executable: String, _ arguments: [String]) -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (127, "\(error)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: Probing

    /// A first look by path (lstat). Nothing is done to a path on the strength of this alone.
    public func probe(_ path: String) -> HelperRules.Probe {
        var st = stat()
        guard lstat(real(path), &st) == 0 else { return HelperRules.Probe(exists: false) }
        return HelperTree.probe(st)
    }

    // MARK: Commands

    public func flushDNSCache() -> HelperReply.Outcome {
        let flush = run("/usr/bin/dscacheutil", ["-flushcache"])
        guard flush.status == 0 else { return .failed(reason: "dscacheutil: \(flush.stderr.trimmingCharacters(in: .whitespacesAndNewlines))", exitStatus: flush.status) }
        let hup = run("/usr/bin/killall", ["-HUP", "mDNSResponder"])
        guard hup.status == 0 else { return .failed(reason: "killall: \(hup.stderr.trimmingCharacters(in: .whitespacesAndNewlines))", exitStatus: hup.status) }
        return .ok
    }

    public func reindexSpotlight(volumePath: String) -> HelperReply.Outcome {
        if let refusal = HelperRules.checkReindex(volumePath: volumePath) { return .refused(reason: refusal.reason) }
        let r = run("/usr/bin/mdutil", ["-E", volumePath])
        return r.status == 0 ? .ok : .failed(reason: "mdutil: \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))", exitStatus: r.status)
    }

    public func launchd(action: HelperLaunchdAction, label: String, plistPath: String) -> HelperReply.Outcome {
        if let refusal = HelperRules.checkLaunchd(action: action, label: label, plistPath: plistPath) { return .refused(reason: refusal.reason) }
        let path = HelperRules.normalized(plistPath)
        let p = probe(path)
        guard p.exists, !p.isSymlink, !p.isDirectory else { return .refused(reason: "plist missing or not a file") }
        guard let plist = NSDictionary(contentsOfFile: real(path)), plist["Label"] as? String == label else {
            return .refused(reason: "plist Label does not match")
        }
        if let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first, HelperRules.isProtectedProgram(program) {
            return .refused(reason: "protected program")
        }
        let arguments: [String] = switch action {
        case .bootout: ["bootout", "system/\(label)"]
        case .bootstrap: ["bootstrap", "system", path]
        case .disable: ["disable", "system/\(label)"]
        case .enable: ["enable", "system/\(label)"]
        }
        let r = run("/bin/launchctl", arguments)
        return r.status == 0 ? .ok : .failed(reason: "launchctl: \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))", exitStatus: r.status)
    }

    // MARK: Listing

    public func list(directory: String) -> HelperReply.Outcome {
        if let refusal = HelperRules.checkList(directory: directory) { return .refused(reason: refusal.reason) }
        guard let folder = HelperTree.openDirectory(real(directory)) else { return .failed(reason: "unreadable", exitStatus: nil) }
        defer { close(folder) }
        guard let names = HelperTree.names(in: folder) else { return .failed(reason: "unreadable", exitStatus: nil) }
        let entries = names.sorted().filter { !$0.hasPrefix(".") }.compactMap { entry(named: $0, in: folder) }
        return .entries(entries)
    }

    private func entry(named name: String, in folder: Int32) -> HelperEntry? {
        guard let st = HelperTree.status(in: folder, name), HelperTree.type(st) != S_IFLNK else { return nil }
        let isDirectory = HelperTree.type(st) == S_IFDIR
        var bytes = Int64(st.st_blocks) * HelperTree.blockBytes
        if isDirectory, let child = HelperTree.openDirectory(in: folder, name) {
            var budget = Self.listSizingBudget
            bytes += HelperTree.bytes(under: child, remaining: &budget)
            close(child)
        }
        return HelperEntry(name: name, isDirectory: isDirectory, allocatedBytes: bytes,
                           modifiedAt: Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)), ownerUID: st.st_uid,
                           inode: UInt64(st.st_ino), isRestricted: st.st_flags & UInt32(SF_RESTRICTED) != 0)
    }

    // MARK: Trash

    /// The user's Trash as the daemon reaches it: the home folder's descriptor and the Trash's name in it. The Trash
    /// itself is never opened or listed: without Full Disk Access macOS keeps even root out of it, but lets root
    /// stat and rename there (measured 2026-11-14). Every rename names ".Trash/<entry>" relative to the home
    /// descriptor with RENAME_NOFOLLOW_ANY, so a Trash swapped for a link fails the call instead of redirecting it.
    struct OpenTrash {
        static let folder = ".Trash"
        var home: Int32

        func entry(_ name: String) -> String { Self.folder + "/" + name }
    }

    /// nil unless the path is "<home>/.Trash", the home is a real directory of that user and its ".Trash" is a real
    /// directory (not a link) that the user owns.
    func openTrash(_ trashPath: String, ownerUID: UInt32) -> OpenTrash? {
        let path = HelperRules.normalized(trashPath)
        guard HelperRules.components(path).last == OpenTrash.folder,
              let home = HelperTree.openDirectory(real(HelperRules.parent(path))) else { return nil }
        guard let homeStatus = HelperTree.status(of: home), homeStatus.st_uid == ownerUID,
              let trash = HelperTree.status(in: home, OpenTrash.folder), HelperTree.type(trash) == S_IFDIR, trash.st_uid == ownerUID else {
            close(home)
            return nil
        }
        return OpenTrash(home: home)
    }

    public func trash(items: [HelperPath], ownerUID: UInt32, trashPath: String) -> HelperReply.Outcome {
        if let refusal = HelperRules.checkTrashDestination(trashPath, ownerUID: ownerUID) { return .refused(reason: refusal.reason) }
        guard let trash = openTrash(trashPath, ownerUID: ownerUID) else { return .refused(reason: HelperReason.notTheUsersTrash) }
        defer { close(trash.home) }
        return .items(items.map { trashOne($0, into: trash, shownAs: trashPath) })
    }

    /// Moves one item into the Trash and changes nothing else about it: no owner, no mode. What root owned stays
    /// root's in the Trash, so nobody can rewrite it there, and `restore` puts back exactly what was removed. (The
    /// user can still delete a root-owned file from their own Trash; a root-owned bundle needs Finder's password
    /// prompt to be emptied, the same as after Finder's own authenticated move.) What landed is compared with the
    /// scanned inode, because the source path could have been swapped between the probe and the rename; a
    /// mismatch moves it straight back.
    func trashOne(_ item: HelperPath, into trash: OpenTrash, shownAs trashPath: String) -> HelperItemResult {
        if let refusal = HelperRules.checkTrash(item) ?? HelperRules.check(item, probe: probe(item.path)) {
            return Self.refusal(item, refusal)
        }
        let source = real(item.path)
        let wanted = HelperRules.components(item.path).last ?? "item"
        guard let name = HelperTree.freeName(in: trash.home, folder: OpenTrash.folder, for: wanted) else {
            return HelperItemResult(path: item.path, outcome: .failed, reason: "no free name in the Trash")
        }
        guard renameatx_np(AT_FDCWD, source, trash.home, trash.entry(name), HelperTree.renameFlags) == 0 else {
            return Self.failed(item, "rename", errno)
        }
        let expected = item.kind == .appBundle ? S_IFDIR : S_IFREG
        guard let landed = HelperTree.statusWithoutLinks(in: trash.home, trash.entry(name)), UInt64(landed.st_ino) == item.inode,
              HelperTree.type(landed) == expected else {
            // Not the scanned item: it goes straight back. If even that fails, the answer says where it is now.
            let undone = renameatx_np(trash.home, trash.entry(name), AT_FDCWD, source, HelperTree.renameFlags) == 0
            return HelperItemResult(path: item.path, outcome: .refused, trashedPath: undone ? nil : trashPath + "/" + name,
                                    reason: HelperReason.changedDuringTheMove)
        }
        return HelperItemResult(path: item.path, outcome: .done, trashedPath: trashPath + "/" + name)
    }

    // MARK: Remove

    public func remove(items: [HelperPath]) -> HelperReply.Outcome {
        .items(items.map(removeOne))
    }

    /// Unlinks one regenerable entry of a system cache or log root. The root is opened once; the entry is checked
    /// (inode, not a link) and removed relative to that descriptor.
    func removeOne(_ item: HelperPath) -> HelperItemResult {
        if let refusal = HelperRules.checkRemove(item) ?? HelperRules.check(item, probe: probe(item.path)) {
            return Self.refusal(item, refusal)
        }
        let path = HelperRules.normalized(item.path)
        guard let name = HelperRules.components(path).last, let folder = HelperTree.openDirectory(real(HelperRules.parent(path))) else {
            return Self.failed(item, "open", errno)
        }
        defer { close(folder) }
        guard let st = HelperTree.status(in: folder, name) else { return Self.refusal(item, HelperRules.Refusal(HelperReason.vanished)) }
        guard UInt64(st.st_ino) == item.inode, HelperTree.type(st) != S_IFLNK else {
            return Self.refusal(item, HelperRules.Refusal(HelperReason.changedSinceScan))
        }
        let ownBytes = Int64(st.st_blocks) * HelperTree.blockBytes
        guard HelperTree.type(st) == S_IFDIR else {
            let failure = unlinkat(folder, name, 0) != 0 ? "unlink \(name): \(HelperTree.describe(errno))" : nil
            return Self.removal(item, freed: ownBytes, failure: failure, gone: HelperTree.status(in: folder, name) == nil)
        }
        switch emptyDirectory(named: name, in: folder, inode: item.inode) {
        case .notTheScannedEntry:
            return Self.refusal(item, HelperRules.Refusal(HelperReason.changedSinceScan))
        case .mountPoint:
            return Self.refused(item, HelperReason.mountPoint)
        case .emptied(let freed, let contentsFailure):
            let rmdirFailure = contentsFailure == nil && unlinkat(folder, name, AT_REMOVEDIR) != 0 ? "rmdir \(name): \(HelperTree.describe(errno))" : nil
            let gone = HelperTree.status(in: folder, name) == nil
            return Self.removal(item, freed: freed + (gone ? ownBytes : 0), failure: contentsFailure ?? rmdirFailure, gone: gone)
        }
    }

    enum Emptying {
        case notTheScannedEntry
        case mountPoint
        /// What was unlinked (allocated bytes before minus what is left) and the first thing that would not go.
        case emptied(freed: Int64, failure: String?)
    }

    /// Sizes and empties one directory entry through its own descriptor. The entry must still be the scanned
    /// directory and must sit on the same file system as the folder it is listed in.
    private func emptyDirectory(named name: String, in folder: Int32, inode: UInt64) -> Emptying {
        guard let entry = HelperTree.openDirectory(in: folder, name) else { return .notTheScannedEntry }
        defer { close(entry) }
        guard let opened = HelperTree.status(of: entry), UInt64(opened.st_ino) == inode else { return .notTheScannedEntry }
        guard let outside = HelperTree.fileSystem(of: folder), let inside = HelperTree.fileSystem(of: entry),
              HelperTree.sameFileSystem(outside, inside) else { return .mountPoint }
        var budget = Self.removeSizingBudget
        let before = HelperTree.bytes(under: entry, remaining: &budget)
        guard let failure = HelperTree.removeContents(of: entry) else { return .emptied(freed: before, failure: nil) }
        var rest = Self.removeSizingBudget
        return .emptied(freed: max(0, before - HelperTree.bytes(under: entry, remaining: &rest)), failure: failure)
    }

    /// A removal's answer: done when the entry is gone; otherwise failed, with the bytes that did go (a folder
    /// emptied except for one file is not "nothing happened").
    static func removal(_ item: HelperPath, freed: Int64, failure: String?, gone: Bool) -> HelperItemResult {
        HelperItemResult(path: item.path, outcome: gone ? .done : .failed, freedBytes: freed, reason: gone ? nil : failure)
    }

    // MARK: Pieces

    static func refusal(_ item: HelperPath, _ refusal: HelperRules.Refusal) -> HelperItemResult {
        HelperItemResult(path: item.path, outcome: refusal.reason == HelperReason.vanished ? .vanished : .refused, reason: refusal.reason)
    }

    static func refused(_ item: HelperPath, _ reason: String) -> HelperItemResult {
        HelperItemResult(path: item.path, outcome: .refused, reason: reason)
    }

    static func failed(_ item: HelperPath, _ step: String, _ code: Int32) -> HelperItemResult {
        HelperItemResult(path: item.path, outcome: .failed, reason: "\(step): \(HelperTree.describe(code))")
    }
}
