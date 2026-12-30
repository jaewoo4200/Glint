// GlintCore engine · ClutterContent: reading the content of a file the clutter walk saw, through its parent's fd and
// O_NOFOLLOW, only while it is still the same regular, single-link, materialized file the walk listed (inode, size
// and mtime), and only when it did not change while being read. Used by the duplicate digests and the image
// fingerprints (streamed); also the bounded small-file read for browser records.
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO

/// What the walk saw of one file: enough to reopen it and prove it is still the same file.
struct ClutterFileRef: Sendable, Hashable {
    var path: String
    var inode: UInt64
    var logicalBytes: Int64
    var mtimeNanoseconds: Int64
    var fsid: UInt64

    var name: String { (path as NSString).lastPathComponent }
    var parentPath: String { (path as NSString).deletingLastPathComponent }
}

enum ClutterContent {
    private static let bufferSize = 256 * 1024

    /// SHA-256 hex of the whole file (`limit` nil) or of its first and last `limit` bytes (a filter, never proof).
    static func digest(of ref: ClutterFileRef, limit: Int?, cache: DigestMemo? = nil, session: ClutterSession? = nil) -> String? {
        if let limit, !(1...bufferSize).contains(limit) { return nil }
        guard session?.proceed() != false else { return nil }
        var newKey: DigestMemo.Key?
        let result: String? = withVerifiedFile(ref) { fd, before in
            if let cache {
                let key = DigestMemo.Key(ref, before, limit: limit)
                if let value = cache.read(key) {
                    session?.hit()
                    return value
                }
                newKey = key
            }
            var hasher = SHA256()
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
            defer { buffer.deallocate() }
            var remaining = limit ?? Int.max
            while remaining > 0 {
                if Task.isCancelled || session?.proceed() == false { return nil }
                let n = read(fd, buffer, min(bufferSize, remaining))
                if n < 0 { return nil }
                if n == 0 { break }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
                remaining -= n
            }
            if let limit, before.st_size > limit {
                // Non-overlapping tail, bounded by `limit`. A shared file header need not trigger a full read.
                let count = min(limit, Int(before.st_size) - limit)
                let n = pread(fd, buffer, count, before.st_size - off_t(count))
                guard n == count else { return nil }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            }
            let digits = Array("0123456789abcdef".utf8)
            var hex = [UInt8]()
            hex.reserveCapacity(64)
            for byte in hasher.finalize() {
                hex.append(digits[Int(byte >> 4)])
                hex.append(digits[Int(byte & 15)])
            }
            return String(decoding: hex, as: UTF8.self)
        }
        if let newKey, let result { cache?.insert(result, for: newKey) }
        return result
    }

    /// The picture's fingerprint, streamed through ImageIO from the verified file (a CGDataProvider over `pread`, so
    /// a big scan is never read whole into memory, and a file cut short while read only fails its decode). A file
    /// over `maxBytes`, one that is not the file the walk saw, or one that changed while read is `.unreadable`.
    static func fingerprint(of ref: ClutterFileRef, maxBytes: Int64, minimumShortSide: Int) -> ImageFingerprint.Reading {
        guard ref.logicalBytes <= maxBytes else { return .unreadable }
        let reading: ImageFingerprint.Reading? = withVerifiedFile(ref) { fd, before in
            guard let provider = FileDataProvider.make(fd: fd, size: before.st_size),
                  let source = CGImageSourceCreateWithDataProvider(provider, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return .unreadable }
            return ImageFingerprint.reading(source, minimumShortSide: minimumShortSide)
        }
        return reading ?? .unreadable
    }

    /// The whole file a scan fingerprinted (volume, inode, modification time), when it is still that regular,
    /// materialized file and at most `maxBytes` long (the review's thumbnails).
    static func data(ofScanned path: String, fsid: UInt64, inode: UInt64, mtimeNanoseconds: Int64, maxBytes: Int64) -> Data? {
        let expected = Expected(path: path, fsid: fsid, inode: inode, mtimeNanoseconds: mtimeNanoseconds,
                                size: .atMost(maxBytes), requiresSingleLink: false)
        return withVerifiedFile(expected) { fd, before in readAll(fd, count: Int(before.st_size)) }
    }

    /// A small regular file by path (a browser's plist), opened without following a symlink in its last component;
    /// nil when missing, dataless, multi-linked or larger than `maxBytes`.
    static func smallFile(atPath path: String, maxBytes: Int) -> Data? {
        let parentPath = (path as NSString).deletingLastPathComponent
        guard case .opened(let parent, _) = Posix.openComponents(parentPath) else { return nil }
        let fd = openat(parent.fd, (path as NSString).lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_flags & UInt32(SF_DATALESS) == 0,
              st.st_size <= off_t(maxBytes) else { return nil }
        return readAll(fd, count: Int(st.st_size))
    }

    /// The volume of a path's parent folder (tests build refs with it).
    static func fsid(ofParentOf path: String) -> UInt64? {
        guard case .opened(let parent, _) = Posix.openComponents((path as NSString).deletingLastPathComponent),
              case .success(let volume) = parent.statfs() else { return nil }
        return Posix.fsid(volume)
    }

    // MARK: Private

    /// Opens the file beneath its parent, checks it is the file the walk saw, runs `body`, then refuses the result
    /// if the file changed (size, mtime, ctime) meanwhile or the task was cancelled.
    private static func withVerifiedFile<T>(_ ref: ClutterFileRef, _ body: (Int32, stat) -> T?) -> T? {
        let expected = Expected(path: ref.path, fsid: ref.fsid, inode: ref.inode, mtimeNanoseconds: ref.mtimeNanoseconds,
                                size: .exactly(ref.logicalBytes), requiresSingleLink: true)
        return withVerifiedFile(expected, body)
    }

    /// What a verified open insists on: the file the scan saw, by volume, inode and modification time, and its size
    /// (exact for a digest, a ceiling for a thumbnail). A multi-linked file is refused where links would mislead.
    private struct Expected {
        enum Size { case exactly(Int64), atMost(Int64) }
        var path: String
        var fsid: UInt64
        var inode: UInt64
        var mtimeNanoseconds: Int64
        var size: Size
        var requiresSingleLink: Bool

        func admits(_ st: stat) -> Bool {
            let sizeFits = switch size {
            case .exactly(let bytes): st.st_size == bytes
            case .atMost(let bytes): st.st_size <= bytes
            }
            return sizeFits && st.st_mode & S_IFMT == S_IFREG && st.st_ino == inode
                && st.st_flags & UInt32(SF_DATALESS) == 0 && (!requiresSingleLink || st.st_nlink == 1)
                && Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec) == mtimeNanoseconds
        }
    }

    private static func withVerifiedFile<T>(_ expected: Expected, _ body: (Int32, stat) -> T?) -> T? {
        guard case .opened(let parent, _) = Posix.openComponents((expected.path as NSString).deletingLastPathComponent),
              case .success(let volume) = parent.statfs(), Posix.fsid(volume) == expected.fsid else { return nil }
        let fd = openat(parent.fd, (expected.path as NSString).lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, expected.admits(before), let value = body(fd, before) else { return nil }
        var after = stat()
        guard !Task.isCancelled, fstat(fd, &after) == 0, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else { return nil }
        return value
    }

    private static func readAll(_ fd: Int32, count: Int) -> Data? {
        var data = Data(count: count)
        let filled = data.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            var offset = 0
            while offset < count {
                if Task.isCancelled { return -1 }
                let n = read(fd, base + offset, min(bufferSize, count - offset))
                if n <= 0 { return n < 0 ? -1 : offset }
                offset += n
            }
            return offset
        }
        return filled == count ? data : nil
    }
}

/// Runs `work` over `inputs` with at most `limit` running at once, handing each result to `collect` on the caller
/// as it arrives (so counters `collect` keeps only grow). Stops starting new work once the task is cancelled.
enum BoundedParallel {
    static func forEach<Input: Sendable, Output: Sendable>(_ inputs: [Input], limit: Int,
                                                         work: @escaping @Sendable (Input) -> Output,
                                                         collect: (Int, Output) -> Void) async {
        await withTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            func start() {
                let index = next, input = inputs[index]
                group.addTask { (index, work(input)) }
                next += 1
            }
            while next < min(max(1, limit), inputs.count) { start() }
            while let (index, output) = await group.next() {
                collect(index, output)
                if next < inputs.count, !Task.isCancelled { start() }
            }
        }
    }
}

/// A CGDataProvider that reads an open file on demand with `pread` (ImageIO asks for the ranges it needs). The fd
/// stays owned by the caller, which keeps it open for as long as the provider is used. A read stops at a cancelled
/// task (the decode then fails).
private enum FileDataProvider {
    private final class Box {
        let fd: Int32
        init(fd: Int32) { self.fd = fd }
    }

    static func make(fd: Int32, size: off_t) -> CGDataProvider? {
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info, !Task.isCancelled else { return 0 }
                let fd = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().fd
                let n = pread(fd, buffer, count, position)
                return n > 0 ? n : 0
            },
            releaseInfo: { info in
                if let info { Unmanaged<Box>.fromOpaque(info).release() }
            })
        // The provider owns the retained box and releases it through `releaseInfo`.
        return CGDataProvider(directInfo: Unmanaged.passRetained(Box(fd: fd)).toOpaque(), size: size, callbacks: &callbacks)
    }
}
