// GlintCore engine · DeletionLog: append-only JSON Lines, one file per month, fsync per line.
import Darwin
import Foundation

public enum HistoryWriteWarning {
    public static let notification = Notification.Name("GlintHistoryWriteWarning")
    public static func report() {
        Log.store.error("Could not save a cleanup record")
        NotificationCenter.default.post(name: notification, object: nil)
    }
}

public actor JSONLDeletionLog: DeletionLogging {
    public let directory: URL
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(directory: URL) { self.directory = directory }

    private func fileURL(for date: Date) -> URL {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: date)
        return directory.appending(path: String(format: "deletions-%04d-%02d.jsonl", c.year ?? 0, c.month ?? 0))
    }

    public func append(_ record: DeletionRecord) async throws(GlintError) {
        let url = fileURL(for: record.ts)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var line = try encoder.encode(record)
            line.append(0x0A)
            let fd = open(url.path(percentEncoded: false), O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw GlintError.posix(code: errno, operation: "open", path: url.path(percentEncoded: false)) }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                throw GlintError.posix(code: errno, operation: "flock", path: url.path(percentEncoded: false))
            }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_uid == getuid() else { throw GlintError.corruptStore(path: url.path(percentEncoded: false)) }
            // A power loss or full disk can leave a torn line. Isolate it before the next valid record.
            if info.st_size > 0 {
                var last: UInt8 = 0
                guard pread(fd, &last, 1, info.st_size - 1) == 1 else {
                    throw GlintError.corruptStore(path: url.path(percentEncoded: false))
                }
                if last != 0x0A { line.insert(0x0A, at: 0) }
            }
            var written = 0
            try line.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                while written < buffer.count {
                    let n = write(fd, buffer.baseAddress! + written, buffer.count - written)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { throw GlintError.posix(code: n < 0 ? errno : EIO, operation: "write", path: url.path(percentEncoded: false)) }
                    written += n
                }
            }
            if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 {
                throw GlintError.posix(code: errno, operation: "fsync", path: url.path(percentEncoded: false))
            }
        } catch let error as GlintError {
            throw error
        } catch {
            throw GlintError.corruptStore(path: url.path(percentEncoded: false))
        }
    }

    public func recent(days: Int) async -> [DeletionRecord] {
        await readHistory(days: days).records
    }

    // Pin the file while checking and reading it. A missing month may be legitimate
    // on a new Mac, but is not proof that previously trashed items are safe to erase.
    private func readMonth(_ url: URL) -> HistoryRead {
        let fd = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return HistoryRead(records: [], complete: false, damaged: errno != ENOENT) }
        defer { close(fd) }
        var st = stat()
        guard flock(fd, LOCK_SH | LOCK_NB) == 0, fstat(fd, &st) == 0,
              st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_uid == getuid(),
              st.st_size > 0, st.st_size <= 256 * 1024 * 1024,
              let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
              data.count == st.st_size else { return HistoryRead(records: [], complete: false, damaged: true) }
        var records = [DeletionRecord]()
        var bad = data.last != 10
        for line in data.dropLast(data.last == 10 ? 1 : 0).split(separator: 10, omittingEmptySubsequences: false) {
            if let record = try? decoder.decode(DeletionRecord.self, from: line) {
                records.append(record)
            } else { bad = true }
        }
        return HistoryRead(records: records, complete: !bad, damaged: bad)
    }

    public func readHistory(days: Int) async -> HistoryRead {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        var urls = Set<URL>()
        var day = Date()
        while day >= cutoff {
            urls.insert(fileURL(for: day))
            day = day.addingTimeInterval(-86_400 * 7)
        }
        urls.insert(fileURL(for: cutoff))
        var records: [DeletionRecord] = []
        var complete = true, damaged = false
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let month = readMonth(url)
            complete = complete && month.complete
            damaged = damaged || month.damaged
            records += month.records.filter { $0.ts >= cutoff }
        }
        return HistoryRead(records: records.reversed().sorted { $0.ts > $1.ts }, complete: complete, damaged: damaged)
    }

    // Only opt-in, whole expired months. Do not rewrite or delete mixed, damaged,
    // unfamiliar or interrupted logs. Lock against concurrent appends until unlink.
    public func expireHistory(keepingDays: Int) async -> Bool {
        guard [30, 90, 365].contains(keepingDays) else { return false }
        let cutoff = Date().addingTimeInterval(-Double(keepingDays) * 86400)
        var dir = stat()
        guard lstat(directory.path(percentEncoded: false), &dir) == 0 else { return errno == ENOENT }
        guard dir.st_mode & S_IFMT == S_IFDIR, dir.st_uid == getuid(),
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return false }
        var success = true
        for url in files where url.lastPathComponent.wholeMatch(of: /deletions-[0-9]{4}-(0[1-9]|1[0-2])\.jsonl/) != nil
            && url.lastPathComponent < fileURL(for: cutoff).lastPathComponent {
            let path = url.path(percentEncoded: false)
            var before = stat(), after = stat()
            guard lstat(path, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { success = false; continue }
            let month = readMonth(url)
            guard month.complete, !month.records.isEmpty,
                  month.records.allSatisfy({ $0.ts < cutoff && fileURL(for: $0.ts).lastPathComponent == url.lastPathComponent }) else {
                success = false; continue
            }
            let results = Set(month.records.filter { $0.phase == .result }.map { $0.runID.uuidString + "|" + $0.path })
            guard month.records.allSatisfy({ results.contains($0.runID.uuidString + "|" + $0.path) }) else { continue }
            let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { success = false; continue }
            defer { close(fd) }
            var opened = stat()
            guard flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &opened) == 0,
                  opened.st_ino == before.st_ino, opened.st_dev == before.st_dev,
                  lstat(path, &after) == 0, after.st_ino == before.st_ino, after.st_dev == before.st_dev,
                  after.st_nlink == 1, after.st_uid == getuid(), after.st_size == before.st_size,
                  after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
                  after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec,
                  unlink(path) == 0 else { success = false; continue }
        }
        return success
    }
}
