import Darwin
import Foundation
import GlintCore

/// Run in a new private /private/tmp/GlintRC* tree. Never uses the live home or a real Trash.
@main struct UpgradeFixture {
    enum Failure: Error { case unsafeRoot, badCommand, badData }

    static func main() async {
        do { try await run() }
        catch {
            print("Fixture failed: \(error)")
            exit(1)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { throw Failure.badCommand }
        let root = URL(filePath: args[2], directoryHint: .isDirectory)
        let path = args[2]
        guard let canonical = realpath(path, nil) else { throw Failure.unsafeRoot }
        defer { free(canonical) }
        var st = stat()
        guard path.hasPrefix("/private/tmp/GlintRC"),
              String(cString: canonical) == path,
              lstat(path, &st) == 0, st.st_uid == getuid(), st.st_mode & 0o077 == 0,
              (st.st_mode & S_IFMT) == S_IFDIR else { throw Failure.unsafeRoot }
        let home = root.appending(path: "home")
        if args[1] == "probe" {
            let service = PermissionService(environment: .fixture(root: root))
            let mail = await service.access(to: home.appending(path: "Library/Mail"))
            let status = await service.fullDiskAccess()
            print("\(status.rawValue) \(mail.rawValue)")
            return
        }
        let dir = home.appending(path: "Library/Application Support/\(AppPaths.bundleID)")
        let target = home.appending(path: "Library/Caches/glint-sample").path(percentEncoded: false)
        let exclusions = IgnoreListStore(url: dir.appending(path: "ignore-list.json"))
        let history = JSONLDeletionLog(directory: dir.appending(path: "Logs"))
        switch args[1] {
        case "seed":
            // Only seed a new tree. A second run must fail without overwriting the old state.
            guard mkdir(home.path(percentEncoded: false), 0o700) == 0 else { throw Failure.unsafeRoot }
            try await exclusions.add([IgnoreRule(addedFrom: .cleanup, target: .path(target))])
            let fp = Fingerprint(fsid: 1, inode: 123, fileType: UInt16(S_IFREG), allocatedBytes: 4096,
                                 mtimeNanoseconds: 1, linkCount: 1, ownerUID: getuid(), flags: 0, birthtimeNanoseconds: 1)
            var row = DeletionRecord(ts: Date().addingTimeInterval(-60), runID: UUID(), phase: .result,
                                     module: .cleanup, origin: .junk(category: "userCaches"), path: target,
                                     fingerprint: fp, bytes: 4096, method: .moveToTrash, outcome: .trashed,
                                     trashedPath: home.appending(path: ".Trash/sample").path(percentEncoded: false))
            try await history.append(row)
            row.restoredAt = Date()
            try await history.append(row)
            print("seeded")
        case "verify":
            let matcher = try await exclusions.load()
            let read = await history.readHistory(days: 30)
            guard matcher.isIgnored(path: target + "/child"), !read.damaged, read.records.count == 2,
                  read.records.allSatisfy({ $0.path == target && $0.bytes == 4096 && $0.outcome == .trashed }),
                  Set(read.records.map(\.runID)).count == 1, read.records.compactMap(\.restoredAt).count == 1
            else { throw Failure.badData }
            print("verified exclusions, receipt and restore")
        default: throw Failure.badCommand
        }
    }
}
