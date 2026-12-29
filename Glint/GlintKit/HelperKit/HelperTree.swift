// GlintHelperKit · HelperTree: descriptor-relative file operations for the daemon.
//
// Root must never resolve a path twice through a folder someone else can write: between an lstat and the call that
// acts on it, the owner of that folder can swap a file for a symlink, a FIFO or another file (review 2026-11-14). So a
// folder is opened once without following a link, checked through the descriptor, and everything below it is reached
// with openat / fstatat / unlinkat / renameatx_np relative to that descriptor.
import Darwin
import Foundation

enum HelperTree {
    static let maximumDepth = 128
    static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    /// O_NONBLOCK so a FIFO put where a file was cannot park the daemon in open().
    static let fileFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
    /// Never over anything, and never through a symbolic link in either path.
    static let renameFlags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)
    static let blockBytes: Int64 = 512
    static let maximumNameAttempts = 1000

    // MARK: Opening and looking

    static func openDirectory(_ path: String) -> Int32? {
        let descriptor = open(path, directoryFlags)
        return descriptor >= 0 ? descriptor : nil
    }

    static func openDirectory(in parent: Int32, _ name: String) -> Int32? {
        let descriptor = openat(parent, name, directoryFlags)
        return descriptor >= 0 ? descriptor : nil
    }

    static func status(of descriptor: Int32) -> stat? {
        var st = stat()
        return fstat(descriptor, &st) == 0 ? st : nil
    }

    /// The entry itself (a symlink is not followed).
    static func status(in directory: Int32, _ name: String) -> stat? {
        var st = stat()
        return fstatat(directory, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st : nil
    }

    /// An entry reached by a path of several names below the descriptor (".Trash/<name>"): no name on the way may be
    /// a link, the last one included. A plain AT_SYMLINK_NOFOLLOW would follow a link put where ".Trash" was.
    static func statusWithoutLinks(in directory: Int32, _ path: String) -> stat? {
        var st = stat()
        return fstatat(directory, path, &st, AT_SYMLINK_NOFOLLOW | AT_SYMLINK_NOFOLLOW_ANY) == 0 ? st : nil
    }

    /// The probe of such an entry. A link anywhere on the path reads as a symbolic link, never as "not there".
    static func probeWithoutLinks(in directory: Int32, _ path: String) -> HelperRules.Probe {
        if let st = statusWithoutLinks(in: directory, path) { return probe(st) }
        return errno == ELOOP ? HelperRules.Probe(exists: true, isSymlink: true) : HelperRules.Probe(exists: false)
    }

    static func type(_ st: stat) -> mode_t { st.st_mode & S_IFMT }

    static func sameFileSystem(_ a: statfs, _ b: statfs) -> Bool {
        a.f_fsid.val.0 == b.f_fsid.val.0 && a.f_fsid.val.1 == b.f_fsid.val.1
    }

    static func fileSystem(of descriptor: Int32) -> statfs? {
        var fs = statfs()
        return fstatfs(descriptor, &fs) == 0 ? fs : nil
    }

    static func probe(_ st: stat) -> HelperRules.Probe {
        HelperRules.Probe(exists: true, isSymlink: type(st) == S_IFLNK, isDirectory: type(st) == S_IFDIR, inode: UInt64(st.st_ino),
                          ownerUID: st.st_uid, isRestricted: st.st_flags & UInt32(SF_RESTRICTED) != 0)
    }

    /// The names in a directory ("." and ".." left out), read through a duplicate of the descriptor.
    static func names(in directory: Int32) -> [String]? {
        let copy = dup(directory)
        guard copy >= 0 else { return nil }
        guard let stream = fdopendir(copy) else {
            close(copy)
            return nil
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }

    /// `name`, or "name 1", "name 2"... (before the extension), whichever is not yet in `folder` (a name relative
    /// to the descriptor, "" for the directory itself). A hint only: the rename that follows is exclusive.
    static func freeName(in directory: Int32, folder: String = "", for name: String) -> String? {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        let prefix = folder.isEmpty ? "" : folder + "/"
        for n in 0..<maximumNameAttempts {
            let candidate = n == 0 ? name : (ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            // ENOENT alone means free: a link on the way (ELOOP) or any other error is not a free name.
            if statusWithoutLinks(in: directory, prefix + candidate) == nil, errno == ENOENT { return candidate }
        }
        return nil
    }

    // MARK: Walking

    /// Allocated bytes of everything under a directory, up to `remaining` entries.
    static func bytes(under directory: Int32, remaining: inout Int, depth: Int = 0) -> Int64 {
        guard remaining > 0, depth < maximumDepth, let names = names(in: directory) else { return 0 }
        var total: Int64 = 0
        for name in names {
            guard remaining > 0, let st = status(in: directory, name) else { continue }
            remaining -= 1
            total += Int64(st.st_blocks) * blockBytes
            guard type(st) == S_IFDIR, let child = openDirectory(in: directory, name) else { continue }
            if let here = fileSystem(of: directory), let there = fileSystem(of: child), sameFileSystem(here, there) {
                total += bytes(under: child, remaining: &remaining, depth: depth + 1)
            }
            close(child)
        }
        return total
    }

    /// Removes everything under a directory (not the directory itself) with unlinkat: a symlink goes as a link, a
    /// directory on another file system is left alone. Returns the first thing that could not be removed.
    static func removeContents(of directory: Int32, depth: Int = 0) -> String? {
        guard depth < maximumDepth else { return "too deep" }
        guard let names = names(in: directory) else { return "unreadable: \(describe(errno))" }
        // Without knowing which file system this is, a mounted volume below could not be told apart: stop.
        guard let home = fileSystem(of: directory) else { return "statfs: \(describe(errno))" }
        var failure: String?
        for name in names {
            guard let st = status(in: directory, name) else { continue }
            guard type(st) == S_IFDIR else {
                if unlinkat(directory, name, 0) != 0 { failure = failure ?? "unlink \(name): \(describe(errno))" }
                continue
            }
            guard let child = openDirectory(in: directory, name) else {
                failure = failure ?? "open \(name): \(describe(errno))"
                continue
            }
            if let other = fileSystem(of: child), sameFileSystem(home, other) {
                failure = failure ?? removeContents(of: child, depth: depth + 1)
                if unlinkat(directory, name, AT_REMOVEDIR) != 0 { failure = failure ?? "rmdir \(name): \(describe(errno))" }
            } else {
                failure = failure ?? "mount point inside: \(name)"
            }
            close(child)
        }
        return failure
    }

    static func describe(_ code: Int32) -> String { String(cString: strerror(code)) }
}
