// GlintCore engine · DirectoryLister: one getattrlistbulk(2) pass over a directory (the same syscall fts and
// FileManager use underneath, without their per-entry overhead), with a readdir + fstatat fallback for file systems
// that reject it. Never follows symlinks. Returns the literal names as stored on disk.
import Darwin
import Foundation

public struct DirectoryEntry: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case file, directory, symlink, other }
    public var name: String
    public var kind: Kind
    public var inode: UInt64
    public var allocatedBytes: Int64      // files only (0 for directories)
    public var linkCount: UInt32          // files only
    public var mtimeNanoseconds: Int64
    public var birthtimeNanoseconds: Int64
    public var ownerUID: UInt32
    public var flags: UInt32
    public var error: Int32               // per-entry ATTR_CMN_ERROR (0 = none)
    public var logicalBytes: Int64 = 0     // content length, independent of sparse/compressed allocation
    public var atimeNanoseconds: Int64 = 0
    public var mountStatus: UInt32 = 0    // ATTR_DIR_MOUNTSTATUS: DIR_MNTSTATUS_MNTPOINT (1), DIR_MNTSTATUS_TRIGGER (2)

    public var isDataless: Bool { flags & UInt32(SF_DATALESS) != 0 }
    public var isFirmlink: Bool { flags & UInt32(SF_FIRMLINK) != 0 }
    /// A directory with another file system mounted on it, or an autofs trigger: never entered.
    public var isMountPoint: Bool { mountStatus & 0x3 != 0 }

    /// A Fingerprint for this entry on the volume `fsid` (the listing directory's volume).
    public func fingerprint(fsid: UInt64) -> Fingerprint {
        let type: UInt16 = switch kind {
        case .file: UInt16(S_IFREG)
        case .directory: UInt16(S_IFDIR)
        case .symlink: UInt16(S_IFLNK)
        case .other: 0
        }
        return Fingerprint(fsid: fsid, inode: inode, fileType: type, allocatedBytes: allocatedBytes,
                           mtimeNanoseconds: mtimeNanoseconds, linkCount: UInt16(clamping: linkCount),
                           ownerUID: ownerUID, flags: flags, birthtimeNanoseconds: birthtimeNanoseconds)
    }
}

public enum DirectoryLister {
    /// Lists every entry of an open directory. Entries whose attributes could not be read keep `error` set and
    /// zeroed fields; they are returned, not dropped, so sizes stay honest ("N unreadable").
    public static func list(_ dir: borrowing DirHandle) -> Result<[DirectoryEntry], PosixError> {
        switch bulkList(dir.fd) {
        case .success(let entries): return .success(entries)
        case .failure(let error):
            // ENOTSUP / EINVAL: a file system without bulk support (some network and FUSE volumes).
            if error.code == ENOTSUP || error.code == EINVAL || error.code == EOPNOTSUPP {
                return readdirList(dir)
            }
            return .failure(error)
        }
    }

    // MARK: getattrlistbulk

    /// ATTR_CMN_RETURNED_ATTRS | NAME | ERROR | OBJTYPE | CRTIME | MODTIME | ACCTIME | OWNERID | FLAGS | FILEID
    /// (0x80000000 | 0x1 | 0x20000000 | 0x8 | 0x200 | 0x400 | 0x1000 | 0x8000 | 0x40000 | 0x02000000), spelled out
    /// because the type-checker gives up on the ten-term expression.
    private static let commonAttrs: UInt32 = 0xA204_9609
    /// ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH
    private static let fileAttrs: UInt32 = 0x205
    /// ATTR_DIR_MOUNTSTATUS
    private static let dirAttrs: UInt32 = 0x4
    private static let bufferSize = 64 * 1024

    private static func bulkList(_ fd: Int32) -> Result<[DirectoryEntry], PosixError> {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(commonAttrs)
        list.dirattr = attrgroup_t(dirAttrs)
        list.fileattr = attrgroup_t(fileAttrs)
        var entries: [DirectoryEntry] = []
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        while true {
            let count = getattrlistbulk(fd, &list, buffer, bufferSize, UInt64(FSOPT_NOFOLLOW))
            if count < 0 { return .failure(PosixError(operation: "getattrlistbulk", path: "<fd>")) }
            if count == 0 { return .success(entries) }
            var cursor = UnsafeRawPointer(buffer)
            for _ in 0..<Int(count) {
                let entryLength = Int(cursor.loadUnaligned(as: UInt32.self))
                entries.append(parse(entry: cursor))
                cursor += entryLength
            }
        }
    }

    /// Returned attributes appear in bit order, except ATTR_CMN_RETURNED_ATTRS (always first) and
    /// ATTR_CMN_ERROR (right after it). Only attributes set in `returned` are present.
    private static func parse(entry start: UnsafeRawPointer) -> DirectoryEntry {
        var p = start + MemoryLayout<UInt32>.size                       // skip the entry length
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size
        var e = DirectoryEntry(name: "", kind: .other, inode: 0, allocatedBytes: 0, linkCount: 0,
                               mtimeNanoseconds: 0, birthtimeNanoseconds: 0, ownerUID: 0, flags: 0, error: 0)
        let common = UInt32(returned.commonattr)
        if common & UInt32(ATTR_CMN_ERROR) != 0 {
            e.error = Int32(bitPattern: p.loadUnaligned(as: UInt32.self))
            p += 4
        }
        if common & UInt32(ATTR_CMN_NAME) != 0 {
            let ref = p.loadUnaligned(as: attrreference_t.self)
            let namePtr = (p + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
            e.name = String(cString: namePtr)
            p += MemoryLayout<attrreference_t>.size
        }
        if common & UInt32(ATTR_CMN_OBJTYPE) != 0 {
            let type = p.loadUnaligned(as: fsobj_type_t.self)
            e.kind = switch Int32(type) {
            case Int32(VREG.rawValue): .file
            case Int32(VDIR.rawValue): .directory
            case Int32(VLNK.rawValue): .symlink
            default: .other
            }
            p += MemoryLayout<fsobj_type_t>.size
        }
        if common & UInt32(ATTR_CMN_CRTIME) != 0 {
            let ts = p.loadUnaligned(as: timespec.self)
            e.birthtimeNanoseconds = Int64(ts.tv_sec) * 1_000_000_000 + Int64(ts.tv_nsec)
            p += MemoryLayout<timespec>.size
        }
        if common & UInt32(ATTR_CMN_MODTIME) != 0 {
            let ts = p.loadUnaligned(as: timespec.self)
            e.mtimeNanoseconds = Int64(ts.tv_sec) * 1_000_000_000 + Int64(ts.tv_nsec)
            p += MemoryLayout<timespec>.size
        }
        if common & UInt32(ATTR_CMN_ACCTIME) != 0 {
            let ts = p.loadUnaligned(as: timespec.self)
            e.atimeNanoseconds = Int64(ts.tv_sec) * 1_000_000_000 + Int64(ts.tv_nsec)
            p += MemoryLayout<timespec>.size
        }
        if common & UInt32(ATTR_CMN_OWNERID) != 0 {
            e.ownerUID = p.loadUnaligned(as: uid_t.self)
            p += MemoryLayout<uid_t>.size
        }
        if common & UInt32(ATTR_CMN_FLAGS) != 0 {
            e.flags = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        if common & UInt32(ATTR_CMN_FILEID) != 0 {
            e.inode = p.loadUnaligned(as: UInt64.self)
            p += 8
        }
        let dir = UInt32(returned.dirattr)
        if dir & dirAttrs != 0 {
            e.mountStatus = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        let file = UInt32(returned.fileattr)
        if file & UInt32(ATTR_FILE_LINKCOUNT) != 0 {
            e.linkCount = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        if file & UInt32(ATTR_FILE_ALLOCSIZE) != 0 {
            e.allocatedBytes = p.loadUnaligned(as: Int64.self)
            p += 8
        }
        if file & UInt32(ATTR_FILE_DATALENGTH) != 0 {
            e.logicalBytes = p.loadUnaligned(as: Int64.self)
        }
        return e
    }

    // MARK: readdir fallback

    private static func readdirList(_ dir: borrowing DirHandle) -> Result<[DirectoryEntry], PosixError> {
        let dup = dir.duplicate()
        guard dup >= 0 else { return .failure(PosixError(operation: "dup", path: "<fd>")) }
        guard let stream = fdopendir(dup) else {
            _ = close(dup)
            return .failure(PosixError(operation: "fdopendir", path: "<fd>"))
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var entries: [DirectoryEntry] = []
        while let dirent = readdir(stream) {
            let name = withUnsafePointer(to: &dirent.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(dirent.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            switch dir.lstat(name) {
            case .success(let st):
                let kind: DirectoryEntry.Kind = switch st.st_mode & S_IFMT {
                case S_IFREG: .file
                case S_IFDIR: .directory
                case S_IFLNK: .symlink
                default: .other
                }
                entries.append(DirectoryEntry(
                    name: name, kind: kind, inode: st.st_ino,
                    allocatedBytes: kind == .directory ? 0 : Int64(st.st_blocks) * 512,
                    linkCount: UInt32(st.st_nlink),
                    mtimeNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
                    birthtimeNanoseconds: Int64(st.st_birthtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_birthtimespec.tv_nsec),
                    ownerUID: st.st_uid, flags: st.st_flags, error: 0,
                    logicalBytes: Int64(st.st_size),
                    atimeNanoseconds: Int64(st.st_atimespec.tv_sec) * 1_000_000_000 + Int64(st.st_atimespec.tv_nsec)))
            case .failure(let error):
                entries.append(DirectoryEntry(name: name, kind: .other, inode: 0, allocatedBytes: 0, linkCount: 0,
                                              mtimeNanoseconds: 0, birthtimeNanoseconds: 0, ownerUID: 0, flags: 0,
                                              error: error.code))
            }
        }
        return .success(entries)
    }
}
