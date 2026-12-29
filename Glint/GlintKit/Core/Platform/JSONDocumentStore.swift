// GlintCore platform · JSONDocumentStore: one Codable value in one JSON file (last-scans.json and friends).
// Writes are atomic (temp file + rename). A file that does not decode is moved aside as <name>.corrupt-<timestamp>
// and the default is returned, so a bad file costs a "welcome back" line, never a launch.
import Darwin
import Foundation

public actor JSONDocumentStore<Value: Codable & Sendable>: DocumentStoring {
    public nonisolated let url: URL
    private let defaultValue: Value

    public init(url: URL, defaultValue: Value) {
        self.url = url
        self.defaultValue = defaultValue
    }

    /// Missing file -> the default. Undecodable -> kept as *.corrupt-<ts>, the default. Unreadable -> throws.
    public func load() async throws(GlintError) -> Value {
        guard let data = try StoreFile.read(url) else { return defaultValue }
        do {
            return try StoreFile.decoder.decode(Value.self, from: data)
        } catch {
            let kept = StoreFile.moveAside(url)
            Log.store.error("\(self.url.lastPathComponent, privacy: .private) did not decode; kept as \(kept?.lastPathComponent ?? "nothing", privacy: .private), using the default")
            return defaultValue
        }
    }

    public func save(_ value: Value) async throws(GlintError) {
        let data: Data
        do {
            data = try StoreFile.encoder.encode(value)
        } catch {
            throw GlintError.corruptStore(path: url.path(percentEncoded: false))
        }
        try StoreFile.writeAtomically(data, to: url)
    }
}

/// File plumbing shared by the JSON stores.
enum StoreFile {
    /// Built per use: JSONEncoder / JSONDecoder are reference types without a Sendable guarantee.
    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(fractionalISO8601))
        }
        return e
    }

    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) { return Date(timeIntervalSinceReferenceDate: seconds) }
            let text = try container.decode(String.self)
            if let date = try? fractionalISO8601.parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not an ISO 8601 date: \(text)")
        }
        return d
    }

    /// Millisecond precision, readable when the user opens the file.
    static let fractionalISO8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// The file's bytes; nil when it does not exist. Any other failure throws (the caller must not treat an unreadable
    /// file as an empty one).
    static func read(_ url: URL) throws(GlintError) -> Data? {
        let path = url.path(percentEncoded: false)
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 {
            let code = errno
            if code == ENOENT { return nil }
            throw GlintError.permissionDenied(path: path, posixCode: code)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            return try handle.readToEnd() ?? Data()
        } catch {
            throw GlintError.posix(code: EIO, operation: "read", path: path)
        }
    }

    /// Temp file in the same directory + rename(2): a reader sees the old file or the new one, never half of one.
    static func writeAtomically(_ data: Data, to url: URL) throws(GlintError) {
        let path = url.path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
        } catch {
            let code = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code
            throw GlintError.posix(code: code.map { Int32(clamping: $0) } ?? EIO, operation: "write", path: path)
        }
    }

    /// "<name>.corrupt-20261022T101530Z" next to the file, with "-2", "-3" ... appended on a collision.
    static func corruptURL(for url: URL, at date: Date = Date()) -> URL {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let stamp = String(format: "%04ld%02ld%02ldT%02ld%02ld%02ldZ", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                           c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        let base = url.lastPathComponent + ".corrupt-" + stamp
        let dir = url.deletingLastPathComponent()
        var candidate = dir.appending(path: base)
        var n = 2
        var st = stat()
        while lstat(candidate.path(percentEncoded: false), &st) == 0 {
            candidate = dir.appending(path: "\(base)-\(n)")
            n += 1
        }
        return candidate
    }

    /// Renames the file to its corrupt name (the original path is then free for the default).
    static func moveAside(_ url: URL) -> URL? {
        let target = corruptURL(for: url)
        return rename(url.path(percentEncoded: false), target.path(percentEncoded: false)) == 0 ? target : nil
    }

    /// Writes `data` to a new corrupt-named file unless an existing <name>.corrupt-* already holds the same bytes.
    /// The original stays where it is.
    static func keepCopy(of data: Data, for url: URL) -> URL? {
        let dir = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".corrupt-"
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? []
        for name in siblings where name.hasPrefix(prefix) {
            let sibling = dir.appending(path: name)
            if let existing = try? read(sibling), existing == data { return sibling }
        }
        let target = corruptURL(for: url)
        do {
            try data.write(to: target, options: [.withoutOverwriting])
            return target
        } catch {
            return nil
        }
    }
}
