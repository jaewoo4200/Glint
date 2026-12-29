// GlintCore engine · ICloudTrashRule: the one narrow exception to "~/Library/Mobile Documents is view-only in every
// module" (ProtectedPath.defaults, reason cloudSynced).
//
// Only the `icloudTrash` Cleanup category, and only for a DIRECT child of one of the three iCloud trash folders:
//   ~/Library/Mobile Documents/com~apple~CloudDocs/.Trash/<item>
//   ~/Library/Mobile Documents/.Trash/<item>
//   ~/Library/Mobile Documents/<app container>/Documents/.Trash/<item>   (never com~apple~CloudDocs/Documents)
// Everything else under Mobile Documents, every other module (잡동사니, 공간 지도), symlinks and the trash folders
// themselves stay refused. Such an item may be dataless (not downloaded): it is admitted with size 0 and removed by
// unlink, which never downloads anything (IOPolicy keeps materialization off; Remover never enters dataless entries).
import Foundation

public enum ICloudTrashRule {
    static let mobileDocuments = ["library", "mobile documents"]
    static let cloudDocsContainer = "com~apple~clouddocs"
    static let trashName = ".trash"

    /// The origin the exception is for.
    public static func isICloudTrashOrigin(_ origin: CandidateOrigin) -> Bool {
        origin == .junk(category: GlintJunkCatalog.icloudTrashID)
    }

    /// `path` is one of the three trash folders (or a per-container one). Case-folded, component-wise.
    public static func isTrashDirectory(_ path: String, home: String) -> Bool {
        guard let rest = belowMobileDocuments(path, home: home) else { return false }
        return isTrash(rest)
    }

    /// `path` is a direct child of an iCloud trash folder.
    public static func isTrashChild(_ path: String, home: String) -> Bool {
        guard let rest = belowMobileDocuments(path, home: home), rest.count >= 2 else { return false }
        return isTrash(Array(rest.dropLast()))
    }

    /// The folders the category may open as roots: the trash folders, and Mobile Documents itself for the
    /// per-container glob (whose matches are admitted only when they are trash children).
    public static func isAllowedRoot(_ path: String, home: String) -> Bool {
        guard let rest = belowMobileDocuments(path, home: home) else { return false }
        return rest.isEmpty || isTrash(rest)
    }

    /// A dataless candidate may be planned only when it is an admitted iCloud trash item of `home`.
    public static func permitsCloudOnly(_ candidate: Candidate, home: String) -> Bool {
        isICloudTrashOrigin(candidate.origin) && isTrashChild(candidate.path, home: home)
    }

    // MARK: Helpers

    /// Components beneath ~/Library/Mobile Documents (case-folded), or nil when `path` is not under it.
    static func belowMobileDocuments(_ path: String, home: String) -> [String]? {
        let c = SafetyPolicy.fold(path)
        let base = SafetyPolicy.fold(home) + mobileDocuments
        guard !home.isEmpty, c.count >= base.count, Array(c.prefix(base.count)) == base else { return nil }
        return Array(c.dropFirst(base.count))
    }

    /// [com~apple~clouddocs, .trash], [.trash] or [<container>, documents, .trash]. An app container never starts with
    /// a dot: ".Trash/Documents/.Trash" is a folder inside the trash, not a container's trash.
    static func isTrash(_ rest: [String]) -> Bool {
        switch rest.count {
        case 1: return rest[0] == trashName
        case 2: return rest[0] == cloudDocsContainer && rest[1] == trashName
        case 3:
            return !rest[0].hasPrefix(".") && rest[0] != cloudDocsContainer && rest[1] == "documents" && rest[2] == trashName
        default: return false
        }
    }
}
