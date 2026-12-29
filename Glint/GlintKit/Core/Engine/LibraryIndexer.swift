// GlintCore engine · LibraryIndexer: the names-only listing of every LibraryLocation, the launchd jobs and the
// package receipts behind one Applications scan. One getattrlistbulk pass per root (~1 s for ~/Library on this
// Mac), launchd plists parsed with PropertyListSerialization, receipts through the injected BOM lister (lsbom in
// Platform; a closure in tests) and cached by the receipts folder's mtime.
import Darwin
import Foundation
import Synchronization

public final class LibraryIndexer: Sendable {
    public typealias BOMLister = @Sendable (_ bomPath: String) async -> [String]

    private let environment: EngineEnvironment
    private let bomLister: BOMLister
    private let includeReceipts: Bool
    private let appLocator: AppLocator?
    private let receiptCache = Mutex<PkgReceiptIndex?>(nil)

    /// - Parameters:
    ///   - bomLister: relative file paths of a receipt's BOM ("./Applications/X.app/Contents/Info.plist" style).
    ///   - includeReceipts: false skips /var/db/receipts entirely (the dev CLI's quick mode).
    ///   - appLocator: finds the apps a job's AssociatedBundleIdentifiers name (BundleProgram resolution); without
    ///     it a BundleProgram outside an app bundle stays unknown.
    public init(environment: EngineEnvironment, bomLister: @escaping BOMLister = { _ in [] }, includeReceipts: Bool = true,
                appLocator: AppLocator? = nil) {
        self.environment = environment
        self.bomLister = bomLister
        self.includeReceipts = includeReceipts
        self.appLocator = appLocator
    }

    public func build(fullDiskAccess: FullDiskAccessStatus, now: Date = Date()) async -> LibraryIndex {
        var entries: [IndexEntry] = []
        var access: [LibraryLocation: RootAccess] = [:]
        for location in LibraryLocation.allCases {
            var state: RootAccess = .absent
            for root in location.paths {
                guard let path = SafetyPolicy.expandLocation(root, environment: environment),
                      environment.refusal(forRoot: path) == nil else { continue }   // a test process sees only its fixture
                switch Self.list(path, location: location) {
                case .success(let listed):
                    entries += listed
                    state = .readable
                case .failure(let error):
                    if state == .absent {
                        state = error.code == EPERM ? .tccDenied : error.isNotFound ? .absent : .posixDenied
                    }
                }
            }
            if location.requiresFullDiskAccess, fullDiskAccess != .granted, state == .readable { state = .tccDenied }
            access[location] = state
        }
        let jobs = await resolvingBundlePrograms(Self.launchdJobs(from: entries, uid: getuid()))
        let receipts = includeReceipts ? await receiptIndex(now: now) : PkgReceiptIndex(receiptsDirModified: .distantPast, receipts: [])
        return LibraryIndex(builtAt: now, entries: entries, access: access, launchdJobs: jobs, receipts: receipts)
    }

    // MARK: Listing

    /// Top-level entries of `path`. Dotfiles: only names starting with ".", never the Trash or Glint's own files.
    static func list(_ path: String, location: LibraryLocation) -> Result<[IndexEntry], PosixError> {
        switch Posix.openComponents(path) {
        case .failed(let error, _): return .failure(error)
        case .redirected: return .failure(PosixError(code: ELOOP, operation: "open", path: path))
        case .opened(let dir, let canonical):
            switch DirectoryLister.list(dir) {
            case .failure(let error): return .failure(error)
            case .success(let listed):
                var out: [IndexEntry] = []
                for entry in listed where entry.error == 0 {
                    if Self.skipped(entry.name, location: location) { continue }
                    if location == .dotfiles, !entry.name.hasPrefix(".") { continue }
                    guard entry.kind == .directory || entry.kind == .file else { continue }
                    let url = URL(filePath: canonical + "/" + entry.name, directoryHint: entry.kind == .directory ? .isDirectory : .notDirectory)
                    out.append(IndexEntry(location: location, name: entry.name, url: url, isDirectory: entry.kind == .directory,
                                          modified: Date(timeIntervalSince1970: Double(entry.mtimeNanoseconds) / 1e9),
                                          ownerUID: entry.ownerUID))
                }
                return .success(out)
            }
        }
    }

    static let skippedNames: Set<String> = [".DS_Store", ".localized", ".Trash", ".Trashes", ".CFUserTextEncoding",
                                            ".bash_history", ".zsh_history", ".ssh", ".gnupg", ".config", ".cache", ".npm"]

    public static func skipped(_ name: String, location: LibraryLocation) -> Bool {
        if skippedNames.contains(name) { return true }
        if location == .dotfiles, name.hasPrefix(".glint") { return true }
        return false
    }

    // MARK: launchd

    /// Jobs whose only program key is BundleProgram, with the verdict BundleProgramResolver gives.
    func resolvingBundlePrograms(_ jobs: [LaunchdJob]) async -> [LaunchdJob] {
        guard let appLocator else { return jobs }
        var resolved: [LaunchdJob] = []
        for job in jobs {
            guard job.bundleProgram != nil, job.program == nil, job.firstArgument == nil, job.programExists == nil else {
                resolved.append(job)
                continue
            }
            var updated = job
            updated.programExists = await BundleProgramResolver.resolve(job, locate: appLocator)
            resolved.append(updated)
        }
        return resolved
    }

    static func launchdJobs(from entries: [IndexEntry], uid: UInt32) -> [LaunchdJob] {
        entries.compactMap { entry in
            guard [.userLaunchAgents, .localLaunchAgents, .localLaunchDaemons].contains(entry.location), !entry.isDirectory,
                  entry.name.hasSuffix(".plist") else { return nil }
            return launchdJob(plistURL: entry.url, domain: entry.location == .localLaunchDaemons ? .system : .gui(uid: uid))
        }
    }

    /// Label, Program / ProgramArguments[0] / BundleProgram and AssociatedBundleIdentifiers of one job plist.
    public static func launchdJob(plistURL: URL, domain: LaunchdDomain) -> LaunchdJob {
        let stem = plistURL.deletingPathExtension().lastPathComponent
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              !plist.isEmpty else {
            return LaunchdJob(plistURL: plistURL, label: stem, domain: domain, associatedBundleIDs: [], isPlaceholder: true)
        }
        let label = (plist["Label"] as? String) ?? stem
        let program = plist["Program"] as? String
        var firstArgument = (plist["ProgramArguments"] as? [String])?.first
        if let first = firstArgument, !first.hasPrefix("/") {
            // A bare command resolves against the standard path.
            firstArgument = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"].map { $0 + "/" + first }.first { access($0, F_OK) == 0 } ?? first
        }
        let bundleProgram = plist["BundleProgram"] as? String
        var associated: [BundleID] = []
        if let s = plist["AssociatedBundleIdentifiers"] as? String { associated = [s.lowercased()] }
        if let a = plist["AssociatedBundleIdentifiers"] as? [String] { associated = a.map { $0.lowercased() } }
        var exists: Bool?
        if let target = program ?? firstArgument, target.hasPrefix("/") {
            exists = target.hasPrefix("/Volumes/") ? nil : programExists(at: target)
        } else if program == nil, firstArgument == nil, let bundleProgram {
            // Relative to the owning bundle: settled here only when the plist sits in that bundle.
            exists = BundleProgramResolver.verdictFromLocation(plistURL: plistURL, bundleProgram: bundleProgram)
        }
        return LaunchdJob(plistURL: plistURL, label: label, domain: domain, program: program, firstArgument: firstArgument,
                          bundleProgram: bundleProgram, associatedBundleIDs: associated, programExists: exists,
                          isPlaceholder: plist["Label"] == nil && program == nil && firstArgument == nil)
    }

    /// Only a missing path means a broken job. Permission, I/O and symlink-loop errors leave its state unknown.
    static func programExists(at path: String) -> Bool? {
        if access(path, F_OK) == 0 { return true }
        return existenceAfterFailure(errno)
    }

    static func existenceAfterFailure(_ code: Int32) -> Bool? {
        switch code {
        case ENOENT, ENOTDIR: false
        default: nil
        }
    }

    // MARK: Receipts

    func receiptIndex(now: Date) async -> PkgReceiptIndex {
        let dir = LibraryLocation.receipts.paths[0]
        var st = stat()
        guard stat(dir, &st) == 0 else { return PkgReceiptIndex(receiptsDirModified: .distantPast, receipts: []) }
        let modified = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec))
        if let cached = receiptCache.withLock({ $0 }), cached.receiptsDirModified == modified { return cached }
        var receipts: [PkgReceipt] = []
        if case .success(let listed) = Self.list(dir, location: .receipts) {
            for entry in listed where entry.name.hasSuffix(".plist") && !entry.isDirectory {
                if Task.isCancelled { break }
                if let receipt = await receipt(plistURL: entry.url) { receipts.append(receipt) }
            }
        }
        let index = PkgReceiptIndex(receiptsDirModified: modified, receipts: receipts.sorted { $0.id < $1.id })
        if !Task.isCancelled { receiptCache.withLock { $0 = index } }   // a cancelled walk is partial: never cached
        return index
    }

    func receipt(plistURL: URL) async -> PkgReceipt? {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let id = (plist["PackageIdentifier"] as? String) ?? plistURL.deletingPathExtension().lastPathComponent
        let prefix = (plist["InstallPrefixPath"] as? String) ?? ""
        let installDate = plist["InstallDate"] as? Date
        let bom = plistURL.deletingPathExtension().appendingPathExtension("bom").path(percentEncoded: false)
        let relative = await bomLister(bom)
        var leaves: [String] = []
        for rel in relative {
            var r = rel
            if r.hasPrefix("./") { r.removeFirst(2) }
            if r == "." || r.isEmpty { continue }
            let joined = ("/" + prefix + "/" + r).replacingOccurrences(of: "//", with: "/")
            leaves.append(EngineEnvironment.normalized(joined))
            if leaves.count >= PkgReceipt.maxLeafPaths { break }
        }
        var st = stat()
        let live = leaves.prefix(50).contains { lstat($0, &st) == 0 }
        return PkgReceipt(id: id, volume: "/", location: prefix, installDate: installDate, sampleLeafPaths: leaves, isLive: live)
    }
}
