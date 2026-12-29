// GlintHelperKit · HelperRestore: the way back for what `trash` moved into the user's Trash (protocol 3).
//
// The Trash belongs to the user, so a restore trusts nothing it finds there by name. The item is first moved (by a
// rename relative to the user's home descriptor, never through a link) into the daemon's own staging folder,
// GlintHelper.stateDirectory/staging, which is root's alone. There it is opened and checked through one descriptor:
// it must be the inode the scan saw and of the right type. A single file (launchd plist, helper tool) must also still
// be root's alone. `trash` never changes an owner, so a file that root owns, that nobody else can write and that has
// one name holds the bytes root wrote; anything else (a file the user owns, as protocol 2 left them, or one with a
// second name) is refused, because root runs what those folders hold. A LaunchDaemons plist is refused as well when
// the program it starts is missing, is reached through a link, or is not root's alone all the way up: a job restored
// next to a planted program would hand root to whoever planted it. An app bundle goes back as it is. Only after the checks is the staged item renamed to its
// original path, never over anything. Whatever is refused returns to the Trash the same way it left.
import Darwin
import Foundation

extension HelperOperations {
    var stagingDirectory: String { real(GlintHelper.stateDirectory) + "/staging" }

    /// Not writable by group or others.
    static let exclusiveWriteMask: mode_t = 0o022
    /// Nobody but the owner may enter.
    static let privateModeMask: mode_t = 0o077
    static let launchDaemonsFolder = "/Library/LaunchDaemons"
    /// The one folder on a program's way that the admin group may write by design. Everything below it must be the
    /// system owner's alone.
    static let sharedProgramFolder = "/Applications"
    /// One restore at a time: staging is keyed by inode, and two requests for one item must not both act on it.
    static let restoreLock = NSLock()

    public func restore(item: HelperPath, trashedPath: String, ownerUID: UInt32, trashPath: String) -> HelperReply.Outcome {
        if let refusal = HelperRules.checkRestore(item, trashedPath: trashedPath, ownerUID: ownerUID, trashPath: trashPath) {
            return .refused(reason: refusal.reason)
        }
        guard let trash = openTrash(trashPath, ownerUID: ownerUID) else { return .refused(reason: HelperReason.notTheUsersTrash) }
        defer { close(trash.home) }
        guard ensurePrivateDirectory(real(GlintHelper.stateDirectory)), ensurePrivateDirectory(stagingDirectory) else {
            return .items([Self.failed(item, "staging folder", errno)])
        }
        let name = HelperRules.components(HelperRules.normalized(trashedPath)).last ?? ""
        return Self.restoreLock.withLock { .items([restoreOne(item, name: name, trash: trash, shownAs: trashPath)]) }
    }

    func restoreOne(_ item: HelperPath, name: String, trash: OpenTrash, shownAs trashPath: String) -> HelperItemResult {
        let original = HelperRules.normalized(item.path)
        let staged = stagingDirectory + "/\(item.inode)"
        // A restore that stopped after staging (the daemon died, or the item could not be returned) left the item
        // here: it is picked up from where it is instead of being looked for in the Trash.
        var st = stat()
        let alreadyStaged = lstat(staged, &st) == 0
        let trashed = alreadyStaged ? HelperTree.probe(st) : HelperTree.probeWithoutLinks(in: trash.home, trash.entry(name))
        if let refusal = HelperRules.checkRestore(item, trashed: trashed, original: probe(original), parent: probe(HelperRules.parent(original))) {
            let result = Self.refusal(item, refusal)
            return alreadyStaged ? returnToTrash(staged, name: name, trash: trash, shownAs: trashPath, after: result) : result
        }
        if !alreadyStaged, renameatx_np(trash.home, trash.entry(name), AT_FDCWD, staged, HelperTree.renameFlags) != 0 {
            return Self.failed(item, "stage", errno)
        }
        // From here the item is where only root can reach it: what is checked is what gets installed.
        if let problem = verifyStaged(item, at: staged) ?? install(item, from: staged, to: real(original)) {
            return returnToTrash(staged, name: name, trash: trash, shownAs: trashPath, after: problem)
        }
        return HelperItemResult(path: item.path, outcome: .done)
    }

    /// nil when the staged item is the scanned one and may go back; otherwise the refusal.
    func verifyStaged(_ item: HelperPath, at staged: String) -> HelperItemResult? {
        let isBundle = item.kind == .appBundle
        let descriptor = open(staged, isBundle ? HelperTree.directoryFlags : HelperTree.fileFlags)
        guard descriptor >= 0 else {
            switch errno {
            case ELOOP: return Self.refused(item, HelperReason.symbolicLink)
            case ENOTDIR: return Self.refused(item, HelperReason.notABundle)
            default: return Self.failed(item, "open", errno)
            }
        }
        defer { close(descriptor) }
        guard let st = HelperTree.status(of: descriptor) else { return Self.failed(item, "fstat", errno) }
        guard UInt64(st.st_ino) == item.inode else { return Self.refused(item, HelperReason.changedSinceScan) }
        if isBundle { return HelperTree.type(st) == S_IFDIR ? nil : Self.refused(item, HelperReason.notABundle) }
        guard HelperTree.type(st) == S_IFREG else { return Self.refused(item, HelperReason.notAFile) }
        guard isSystemOwnersAlone(st), st.st_nlink == 1 else { return Self.refused(item, HelperReason.notRoots) }
        if HelperRules.parent(HelperRules.normalized(item.path)) == Self.launchDaemonsFolder, let problem = jobProgramProblem(plistAt: staged) {
            return Self.refused(item, problem)
        }
        return nil
    }

    /// Owned by the system owner and writable by nobody else.
    func isSystemOwnersAlone(_ st: stat) -> Bool {
        st.st_uid == systemOwner && st.st_mode & Self.exclusiveWriteMask == 0
    }

    /// A launchd job is as trustworthy as the program it starts. The staged plist (root's own bytes, in root's own
    /// folder) must name an absolute program that is, right now, a regular file with one name that is the system
    /// owner's alone, reached without a single link, through folders that are the system owner's alone too (but for
    /// /Applications itself, which the admin group may write: what is planted there is not the system owner's, and
    /// what is linked there is refused). nil when the program passes, else the reason.
    func jobProgramProblem(plistAt staged: String) -> String? {
        guard let plist = NSDictionary(contentsOfFile: staged),
              let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first,
              program.hasPrefix("/") else { return HelperReason.unreadableJob }
        let path = HelperRules.normalized(program)
        let descriptor = open(real(path), O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return HelperReason.programNotRoots }
        defer { close(descriptor) }
        guard let st = HelperTree.status(of: descriptor), HelperTree.type(st) == S_IFREG, isSystemOwnersAlone(st), st.st_nlink == 1,
              foldersAreTheSystemOwners(above: path) else { return HelperReason.programNotRoots }
        return nil
    }

    /// Every folder from the program's own up to the root is a real directory that is the system owner's alone.
    func foldersAreTheSystemOwners(above path: String) -> Bool {
        var folder = HelperRules.parent(path)
        while folder != "/" {
            var st = stat()
            guard lstat(real(folder), &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return false }
            guard isSystemOwnersAlone(st) || (folder == Self.sharedProgramFolder && st.st_uid == systemOwner) else { return false }
            folder = HelperRules.parent(folder)
        }
        return true
    }

    /// The staged item to its original path, never over anything and never through a link. nil when it is there.
    func install(_ item: HelperPath, from staged: String, to destination: String) -> HelperItemResult? {
        guard renamex_np(staged, destination, HelperTree.renameFlags) != 0 else { return nil }
        switch errno {
        case EEXIST, ENOTEMPTY: return Self.refused(item, HelperReason.destinationExists)
        case ENOENT, ENOTDIR: return Self.refused(item, HelperReason.destinationFolderMissing)
        default: return Self.failed(item, "install", errno)
        }
    }

    /// A staged item that may not go back returns to the Trash it came from, by the same link-refusing rename:
    /// under its name, or the next free one (the result then says where). If even that fails it stays staged, and
    /// the next restore of the same item picks it up from there.
    func returnToTrash(_ staged: String, name: String, trash: OpenTrash, shownAs trashPath: String,
                       after problem: HelperItemResult) -> HelperItemResult {
        if renameatx_np(AT_FDCWD, staged, trash.home, trash.entry(name), HelperTree.renameFlags) == 0 { return problem }
        if let free = HelperTree.freeName(in: trash.home, folder: OpenTrash.folder, for: name),
           renameatx_np(AT_FDCWD, staged, trash.home, trash.entry(free), HelperTree.renameFlags) == 0 {
            return HelperItemResult(path: problem.path, outcome: problem.outcome, trashedPath: trashPath + "/" + free, reason: problem.reason)
        }
        let held = "\(problem.reason ?? "not restored"); \(HelperReason.heldByTheHelper)"
        return HelperItemResult(path: problem.path, outcome: .failed, reason: held)
    }

    /// One of the daemon's own folders: created 0700, or verified to be a real directory of this process's user
    /// that nobody else can enter. Anything else fails closed.
    func ensurePrivateDirectory(_ path: String) -> Bool {
        var st = stat()
        if lstat(path, &st) != 0 {
            guard errno == ENOENT, mkdir(path, 0o700) == 0 || errno == EEXIST, lstat(path, &st) == 0 else { return false }
        }
        guard st.st_mode & S_IFMT == S_IFDIR, st.st_uid == geteuid(), st.st_mode & Self.privateModeMask == 0 else {
            errno = EPERM
            return false
        }
        return true
    }
}
