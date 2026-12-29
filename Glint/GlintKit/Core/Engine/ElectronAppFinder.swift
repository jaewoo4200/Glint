// GlintCore engine · ElectronAppFinder: the live ElectronAppFinding. Lists the top level of /Applications and
// ~/Applications through the fd lister (no symlink followed, nothing dataless entered), keeps the bundles that carry
// Contents/Frameworks/Electron Framework.framework and reads their Info.plist for the identifier and the names the
// app's Application Support folder may have (SYNTHESIS a.1.1, CMElectronAppsCacheScanTask, behaviour level).
import Darwin
import Foundation

public struct ElectronAppFinder: ElectronAppFinding {
    static let frameworkComponents = ["Contents", "Frameworks", "Electron Framework.framework"]
    /// Info.plist files above this are not app bundle metadata.
    static let maxInfoPlistBytes = 1 << 20

    private let environment: EngineEnvironment
    private let folders: [String]

    /// - Parameter folders: "~"-relative or absolute app folders; the default is /Applications and ~/Applications.
    public init(environment: EngineEnvironment, folders: [String] = ["/Applications", "~/Applications"]) {
        self.environment = environment
        self.folders = folders
    }

    public func electronApps() async -> [ElectronApp] {
        var apps: [ElectronApp] = []
        var seen: Set<BundleID> = []
        for folder in folders {
            let path = environment.expand(folder)
            guard environment.refusal(forRoot: path) == nil else { continue }
            guard case .opened(let dir, let canonical) = Posix.openComponents(path),
                  case .success(let entries) = DirectoryLister.list(dir) else {
                Log.scan.info("Electron apps: \(folder, privacy: .private) could not be listed")
                continue
            }
            for entry in entries.sorted(by: { $0.name < $1.name })
            where entry.kind == .directory && !entry.isDataless && entry.name.hasSuffix(".app") {
                if Task.isCancelled { return apps }
                guard case .success(let bundle) = dir.openChild(entry.name, beneath: true) else {
                    Log.scan.info("Electron apps: \(entry.name, privacy: .private) could not be opened")
                    continue
                }
                guard let app = Self.electronApp(bundle: bundle, path: canonical + "/" + entry.name),
                      seen.insert(app.bundleID.lowercased()).inserted else { continue }
                apps.append(app)
            }
        }
        return apps
    }

    /// The app described by an open bundle directory, when it embeds the Electron framework and names itself.
    static func electronApp(bundle: borrowing DirHandle, path: String) -> ElectronApp? {
        guard case .success(let st) = bundle.lstat(frameworkComponents.joined(separator: "/")),
              st.st_mode & S_IFMT == S_IFDIR else { return nil }   // not an Electron app: nothing to say
        guard let data = bundle.readRegularFile("Contents/Info.plist", maxBytes: maxInfoPlistBytes),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            Log.scan.info("Electron apps: \((path as NSString).lastPathComponent, privacy: .private) has no readable identifier")
            return nil
        }
        let name = info["CFBundleName"] as? String
        let display = info["CFBundleDisplayName"] as? String
        let executable = info["CFBundleExecutable"] as? String
        var candidates: [String] = []
        for value in [name, display, executable] {
            guard let value, !value.isEmpty, !candidates.contains(value) else { continue }
            candidates.append(value)
        }
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return ElectronApp(bundleID: bundleID, name: display ?? name ?? stem, appPath: path,
                           executableName: executable ?? stem, supportFolderCandidates: candidates)
    }
}

extension DirHandle {
    /// The bytes of a regular file beneath this directory (openat with O_RESOLVE_BENEATH | O_NOFOLLOW_ANY), or nil
    /// when it is missing, a symlink, not a regular file, dataless (never downloaded here) or larger than `maxBytes`.
    public func readRegularFile(_ relativePath: String, maxBytes: Int) -> Data? {
        // Check the type after opening without waiting for a writer if metadata was replaced by a FIFO.
        let file = openat(fd, relativePath, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_RESOLVE_BENEATH | O_NOFOLLOW_ANY)
        guard file >= 0 else { return nil }
        defer { _ = Darwin.close(file) }
        var st = Darwin.stat()
        guard fstat(file, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_flags & UInt32(SF_DATALESS) == 0,
              st.st_size >= 0, st.st_size <= off_t(maxBytes) else { return nil }
        var data = Data(count: Int(st.st_size))
        let read = data.withUnsafeMutableBytes { buffer -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            var total = 0
            while total < buffer.count {
                let n = Darwin.read(file, base + total, buffer.count - total)
                if n <= 0 { return n < 0 ? -1 : total }
                total += n
            }
            return total
        }
        guard read == Int(st.st_size) else { return nil }
        return data
    }
}
