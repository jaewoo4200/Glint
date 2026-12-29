// GlintCore engine · InstallerFinder: disk images and installer packages lying around in Downloads and Desktop.
// A directory walk (depth 3, no packages, no symlinks) rather than Spotlight, so it works without an index and
// reports exactly what is on disk; `kMDItemWhereFroms` comes from the extended attribute Safari/Chrome write.
import Darwin
import Foundation

public typealias InstallerReview = @Sendable (URL) -> Bool
public typealias InstallerReviewFactory = @Sendable () -> InstallerReview

public struct InstallerFinder: InstallerFinding {
    private let policy: SafetyPolicy
    private let review: InstallerReviewFactory?
    private let attachedImagePaths: @Sendable () async -> Set<String>
    private let appNames: @Sendable () async -> [String]

    public static let extensions: [String: InstallerKind] = ["dmg": .dmg, "pkg": .pkg, "mpkg": .pkg, "zip": .zip, "xip": .zip]

    /// `attachedImagePaths`: backing files of mounted disk images (hdiutil info) so a mounted image is reported, not
    /// offered; `appNames`: installed app names for the "matches an installed app" hint.
    public init(policy: SafetyPolicy, review: InstallerReviewFactory? = nil, attachedImagePaths: @escaping @Sendable () async -> Set<String> = { [] },
                appNames: @escaping @Sendable () async -> [String] = { [] }) {
        self.policy = policy
        self.review = review
        self.attachedImagePaths = attachedImagePaths
        self.appNames = appNames
    }

    public func installers(in scopes: [InstallerScope], ignore: IgnoreMatcher) async -> [InstallerFile] {
        let attached = await attachedImagePaths()
        let names = await appNames()
        var files: [InstallerFile] = []
        var permits: InstallerReview?
        for scope in scopes {
            guard case .success(let root) = policy.makeRoot(.installers(scope)) else { continue }
            guard case .opened(let dir, _) = Posix.openComponents(root.canonicalPath) else { continue }
            var found: [(relative: [String], entry: DirectoryEntry)] = []
            Self.walk(dir, relative: [], depth: 0, into: &found)
            for (relative, entry) in found {
                let url = URL(filePath: root.canonicalPath).appending(path: relative.joined(separator: "/"))
                let kind = Self.extensions[(entry.name as NSString).pathExtension.lowercased()]!
                let path = url.path(percentEncoded: false)
                let whereFroms = Self.whereFroms(path)
                let isMounted = attached.contains(EngineEnvironment.normalized(path))
                var file = InstallerFile(id: path, url: url, kind: kind, bytes: entry.allocatedBytes, whereFroms: whereFroms,
                                         matchingAppName: Self.matchingApp(for: entry.name, among: names), isMounted: isMounted)
                if kind != .zip, permits == nil { permits = review?() }
                if isMounted {
                    file.refusal = .busy
                } else if kind != .zip, permits?(url) == false {
                    file.refusal = .protectedUserData("installerEvidence")
                } else {
                    switch policy.admit(url, root: root, origin: .installer(kind), disposal: .moveToTrash, ignore: ignore) {
                    case .success(var c):
                        c.allocatedBytes = entry.allocatedBytes
                        c.newestModification = Date(timeIntervalSince1970: Double(entry.mtimeNanoseconds) / 1e9)
                        file.candidate = c
                    case .failure(let r):
                        if r == .ignoredByUser { continue }
                        file.refusal = r
                    }
                }
                files.append(file)
            }
        }
        return files.sorted { $0.bytes > $1.bytes }
    }

    private static func walk(_ dir: borrowing DirHandle, relative: [String], depth: Int,
                             into found: inout [(relative: [String], entry: DirectoryEntry)]) {
        guard depth <= 3, case .success(let entries) = DirectoryLister.list(dir) else { return }
        for entry in entries where entry.error == 0 {
            let ext = (entry.name as NSString).pathExtension.lowercased()
            if entry.kind == .file, extensions[ext] != nil, entry.allocatedBytes > 0 {
                found.append((relative + [entry.name], entry))
            } else if entry.kind == .directory, !entry.isDataless, !entry.isMountPoint, !entry.name.hasPrefix("."),
                      !entry.name.hasSuffix(".app"), !entry.name.contains(".") || ext.isEmpty {
                if case .success(let child) = dir.openChild(entry.name, beneath: true) {
                    walk(child, relative: relative + [entry.name], depth: depth + 1, into: &found)
                }
            }
        }
    }

    /// The `com.apple.metadata:kMDItemWhereFroms` extended attribute (a binary plist array of URLs).
    static func whereFroms(_ path: String) -> [String] {
        let name = "com.apple.metadata:kMDItemWhereFroms"
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard getxattr(path, name, &buffer, size, 0, XATTR_NOFOLLOW) == size,
              let plist = try? PropertyListSerialization.propertyList(from: Data(buffer), format: nil) as? [String] else { return [] }
        return plist
    }

    /// "Google Chrome 118.dmg" matches an installed "Google Chrome"; needs ≥ 5 significant characters in common.
    public static func matchingApp(for fileName: String, among names: [String]) -> String? {
        let base = (fileName as NSString).deletingPathExtension.lowercased()
        let normalized = base.replacingOccurrences(of: "[^a-z0-9가-힣]+", with: " ", options: .regularExpression)
        for name in names.sorted(by: { $0.count > $1.count }) {
            let n = name.lowercased().replacingOccurrences(of: "[^a-z0-9가-힣]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            guard n.count >= 5 else { continue }
            if normalized.contains(n) { return name }
        }
        return nil
    }
}
