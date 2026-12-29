// GlintCore engine · Posix: thin, explicit wrappers over the few syscalls the engines use. Every path-taking call
// here is relative to an open directory fd and refuses symlinks, so no engine ever re-resolves a string path
// between a check and an action.
import Darwin
import Foundation

/// An open directory. Non-copyable: closed exactly once when it goes out of scope.
public struct DirHandle: ~Copyable, @unchecked Sendable {
    public let fd: Int32

    fileprivate init(fd: Int32) { self.fd = fd }

    deinit { _ = Darwin.close(fd) }

    /// open(2) an absolute directory path. O_NOFOLLOW only refuses a symlink as the LAST component; callers that
    /// must refuse every symlink open component by component (`Posix.openComponents`).
    public static func open(path: String, noFollow: Bool = true) -> Result<DirHandle, PosixError> {
        var flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        if noFollow { flags |= O_NOFOLLOW }
        let fd = Darwin.open(path, flags)
        return fd >= 0 ? .success(DirHandle(fd: fd)) : .failure(PosixError(operation: "open", path: path))
    }

    /// openat(2) a child directory by its literal name. `beneath` adds O_RESOLVE_BENEATH | O_NOFOLLOW_ANY so a
    /// multi-component relative path can neither escape this directory nor cross any symlink.
    public func openChild(_ name: String, beneath: Bool = true) -> Result<DirHandle, PosixError> {
        // O_NOFOLLOW together with O_RESOLVE_BENEATH | O_NOFOLLOW_ANY is EINVAL on macOS 26; O_NOFOLLOW_ANY
        // already refuses a symlink in every position, including the last.
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | (beneath ? O_RESOLVE_BENEATH | O_NOFOLLOW_ANY : O_NOFOLLOW)
        let child = openat(fd, name, flags)
        return child >= 0 ? .success(DirHandle(fd: child)) : .failure(PosixError(operation: "openat", path: name))
    }

    /// fstatat(2) with AT_SYMLINK_NOFOLLOW (an lstat relative to this directory).
    public func lstat(_ name: String) -> Result<stat, PosixError> {
        var st = Darwin.stat()
        let r = fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW)
        return r == 0 ? .success(st) : .failure(PosixError(operation: "fstatat", path: name))
    }

    /// fstat(2) of the directory itself.
    public func stat() -> Result<stat, PosixError> {
        var st = Darwin.stat()
        let r = fstat(fd, &st)
        return r == 0 ? .success(st) : .failure(PosixError(operation: "fstat", path: "<fd>"))
    }

    /// fstatfs(2) of the volume this directory is on.
    public func statfs() -> Result<statfs, PosixError> {
        var sfs = Darwin.statfs()
        let r = fstatfs(fd, &sfs)
        return r == 0 ? .success(sfs) : .failure(PosixError(operation: "fstatfs", path: "<fd>"))
    }

    /// F_GETPATH: the kernel's current path for this directory (follows firmlinks, so /System/Volumes/Data/Users
    /// comes back as /Users).
    public func currentPath() -> Result<String, PosixError> {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let r = fcntl(fd, F_GETPATH, &buffer)
        guard r == 0 else { return .failure(PosixError(operation: "F_GETPATH", path: "<fd>")) }
        return .success(buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
    }

    /// unlinkat(2) of a child by literal name. Never follows symlinks (the link itself goes). `busyCheck` adds
    /// AT_NODELETEBUSY: a file open by any process stays, with EBUSY.
    public func unlink(_ name: String, isDirectory: Bool, busyCheck: Bool = true) -> Result<Void, PosixError> {
        var flags: Int32 = 0
        if isDirectory { flags |= AT_REMOVEDIR }
        if busyCheck { flags |= AT_NODELETEBUSY }
        let r = unlinkat(fd, name, flags)
        return r == 0 ? .success(()) : .failure(PosixError(operation: "unlinkat", path: name))
    }

    /// renameatx_np(2) of a child to a new name in the same directory, with RENAME_EXCL (never replace),
    /// RENAME_NOFOLLOW_ANY and RENAME_RESOLVE_BENEATH.
    public func renameChild(_ name: String, to newName: String) -> Result<Void, PosixError> {
        let flags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY | RENAME_RESOLVE_BENEATH)
        let r = renameatx_np(fd, name, fd, newName, flags)
        return r == 0 ? .success(()) : .failure(PosixError(operation: "renameatx_np", path: name))
    }

    /// readlinkat(2) of a child symlink.
    public func readLink(_ name: String) -> Result<String, PosixError> {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        let n = readlinkat(fd, name, &buffer, Int(MAXPATHLEN))
        guard n >= 0 else { return .failure(PosixError(operation: "readlinkat", path: name)) }
        return .success(String(decoding: buffer[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    /// Duplicates the descriptor for a fdopendir/readdir pass (fdopendir takes ownership of the fd it gets).
    func duplicate() -> Int32 { fcntl(fd, F_DUPFD_CLOEXEC, 0) }
}

public struct PosixError: Error, Sendable, Hashable, CustomStringConvertible {
    public let code: Int32
    public let operation: String
    public let path: String

    public init(code: Int32 = errno, operation: String, path: String) {
        self.code = code
        self.operation = operation
        self.path = path
    }

    public var description: String { "\(operation)(\(path)): \(String(cString: strerror(code))) [\(code)]" }
    public var isNotFound: Bool { code == ENOENT || code == ENOTDIR }
    public var isSymlink: Bool { code == ELOOP || code == ENOTCAPABLE }
    public var isBusy: Bool { code == EBUSY }
}

public enum Posix {
    /// Opens an absolute path one component at a time with O_NOFOLLOW, so a symlinked component is reported as
    /// `.redirected(atComponent:target:)` instead of silently followed. The caller decides whether to continue
    /// along the target. Returns the handle of the last directory and the canonical (F_GETPATH) path.
    public enum ComponentOpen: ~Copyable {
        case opened(DirHandle, canonicalPath: String)
        case redirected(atComponent: String, prefix: String, target: String)
        case failed(PosixError, prefix: String)
    }

    public static func openComponents(_ path: String) -> ComponentOpen {
        // /var, /tmp and /etc are symlinks on the boot volume; spell them as /private/... up front so they are not
        // reported as redirections of every temporary path.
        let path = EngineEnvironment.normalized(path)
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var current: DirHandle
        switch DirHandle.open(path: "/", noFollow: false) {
        case .success(let h): current = h
        case .failure(let e): return .failed(e, prefix: "/")
        }
        var prefix = ""
        for component in components {
            switch current.openChild(component, beneath: false) {
            case .success(let next):
                current = next
                prefix += "/" + component
            case .failure(let error):
                if error.isSymlink || error.code == ENOTDIR {
                    if case .success(let target) = current.readLink(component) {
                        return .redirected(atComponent: component, prefix: prefix, target: target)
                    }
                }
                return .failed(error, prefix: prefix + "/" + component)
            }
        }
        switch current.currentPath() {
        case .success(let canonical): return .opened(current, canonicalPath: canonical)
        case .failure(let e): return .failed(e, prefix: prefix)
        }
    }

    /// fsid_t as one UInt64 (val[0] low, val[1] high).
    public static func fsid(_ sfs: statfs) -> UInt64 {
        UInt64(UInt32(bitPattern: sfs.f_fsid.val.0)) | (UInt64(UInt32(bitPattern: sfs.f_fsid.val.1)) << 32)
    }

    public static func string(_ tuple: (CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar)) -> String {
        withUnsafeBytes(of: tuple) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    /// f_mntonname / f_mntfromname are MAXPATHLEN char arrays.
    public static func mountString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }
}

extension Fingerprint {
    /// From an lstat result plus the volume fsid of the directory the item was stat'ed in.
    public init(stat st: stat, fsid: UInt64) {
        self.init(fsid: fsid,
                  inode: st.st_ino,
                  fileType: st.st_mode & S_IFMT,
                  allocatedBytes: Int64(st.st_blocks) * 512,
                  mtimeNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
                  linkCount: st.st_nlink,
                  ownerUID: st.st_uid,
                  flags: st.st_flags,
                  birthtimeNanoseconds: Int64(st.st_birthtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_birthtimespec.tv_nsec))
    }
}

extension VolumeIdentity {
    /// From fstatfs plus the optional ATTR_VOL_UUID / creation date.
    public init(statfs sfs: statfs, volumeUUID: String?, creationDate: Date?) {
        self.init(fsid: Posix.fsid(sfs),
                  volumeUUID: volumeUUID,
                  mountedFrom: Posix.mountString(sfs.f_mntfromname),
                  fsTypeName: Posix.string(sfs.f_fstypename),
                  creationDate: creationDate,
                  ignoresOwnership: sfs.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0)
    }
}
