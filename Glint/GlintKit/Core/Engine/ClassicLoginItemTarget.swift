// GlintCore engine · ClassicLoginItemTarget: the one judgement of where a classic ("open at login") entry points,
// shared by 성능's login-item list (LoginItemsEngine, FakeLoginItems), 정리's "brokenLoginItems" rows (ToolRunner,
// FakeToolRunner) and the uninstaller, so every screen lists the same entries.
//
// Broken means: the entry has no URL any more, or its file URL names a path that does not exist while the volume it
// would live on is mounted. A target on an unmounted volume, a non-file URL, or a path whose state cannot be read
// (permission, I/O) is NOT broken: the entry stays.
//
// A row of the `.brokenLoginItems` tool listing is a SimulatorDevice (the shape every tool listing returns): `id` is
// the entry's item id, `name` its display name, `runtime` its URL as a string ("" when it has none). The command built
// from a row carries the id and the URL and nothing else.
import Darwin
import Foundation

public enum ClassicLoginItemTarget {
    public enum State: Sendable, Hashable {
        case present
        case gone
        case unknown
    }

    /// How the file system is asked. `exists` answers nil when it cannot tell; `isVolumeMounted` answers for the
    /// volume a path would live on (nil: cannot tell).
    public struct Probe: Sendable {
        public var exists: @Sendable (String) -> Bool?
        public var isVolumeMounted: @Sendable (String) -> Bool?

        public init(exists: @escaping @Sendable (String) -> Bool?, isVolumeMounted: @escaping @Sendable (String) -> Bool?) {
            self.exists = exists
            self.isVolumeMounted = isVolumeMounted
        }

        /// lstat-free existence (`access(F_OK)`, ENOENT / ENOTDIR only mean "gone") and statfs for /Volumes/<name>.
        public static let live = Probe(exists: { LibraryIndexer.programExists(at: $0) },
                                       isVolumeMounted: { ClassicLoginItemTarget.liveVolumeMounted($0) })
    }

    /// Where the external volumes are mounted; anything else lives on the start-up disk, which is always mounted.
    static let volumesFolder = "Volumes"
    /// `SimulatorDevice.state` of a login-item row (says what kind of row it is; never read as a device state).
    public static let rowState = "classicLoginItem"

    // MARK: Judgement

    public static func state(of item: ClassicLoginItem, probe: Probe) -> State {
        guard let url = item.url else { return .gone }
        guard let path = standardizedPath(url) else { return .unknown }
        switch probe.exists(path) {
        case true?: return .present
        case nil: return .unknown
        case false?: return probe.isVolumeMounted(path) == true ? .gone : .unknown
        }
    }

    public static func isBroken(_ item: ClassicLoginItem, probe: Probe) -> Bool {
        state(of: item, probe: probe) == .gone
    }

    /// `LoginItem.programExists` of a classic row: false when broken, true when the target is there, nil otherwise.
    public static func programExists(_ item: ClassicLoginItem, probe: Probe) -> Bool? {
        switch state(of: item, probe: probe) {
        case .present: true
        case .gone: false
        case .unknown: nil
        }
    }

    /// The standardized path of a file URL ("." and ".." resolved, "/private" for /var, /tmp, /etc), nil otherwise.
    public static func standardizedPath(_ url: URL) -> String? {
        guard url.isFileURL else { return nil }
        return EngineEnvironment.normalized(url.standardizedFileURL.path(percentEncoded: false))
    }

    /// The entry opens `bundle` itself or something inside it. Compared component by component, so
    /// "/Applications/Foo.app" never matches "/Applications/Foo.app2" or "/Applications/Foo.appendix".
    public static func points(_ item: ClassicLoginItem, into bundle: URL) -> Bool {
        guard let url = item.url, let target = standardizedPath(url), let root = standardizedPath(bundle) else { return false }
        let targetParts = EngineEnvironment.components(target)
        let rootParts = EngineEnvironment.components(root)
        guard !rootParts.isEmpty, targetParts.count >= rootParts.count else { return false }
        return Array(targetParts.prefix(rootParts.count)) == rootParts
    }

    /// The folder names of a Trash: the user's (~/.Trash) and a volume's (<mount>/.Trashes/<uid>).
    static let trashFolderNames: Set<String> = [".Trash", ".Trashes"]

    /// The URL names a place inside a Trash folder (a path component is `.Trash` or `.Trashes`).
    public static func isInTrash(_ url: URL) -> Bool {
        guard let path = standardizedPath(url) else { return false }
        return EngineEnvironment.components(path).contains(where: trashFolderNames.contains)
    }

    // MARK: Volumes

    /// "/Volumes/<name>" for a path on an external volume, nil for the start-up disk.
    static func volumeMountPoint(forPath path: String) -> String? {
        let parts = EngineEnvironment.components(path)
        guard parts.count >= 2, parts[0] == volumesFolder else { return nil }
        return "/" + volumesFolder + "/" + parts[1]
    }

    /// The start-up disk is mounted; /Volumes/<name> is mounted when statfs says that very folder is a mount point.
    static func liveVolumeMounted(_ path: String) -> Bool? {
        guard let mountPoint = volumeMountPoint(forPath: path) else { return true }
        var info = statfs()
        guard statfs(mountPoint, &info) == 0 else { return errno == ENOENT ? false : nil }
        let mountedOn = withUnsafeBytes(of: info.f_mntonname) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return mountedOn == mountPoint
    }

    // MARK: Tool rows

    /// The row of the `.brokenLoginItems` listing for one entry.
    public static func row(_ item: ClassicLoginItem) -> SimulatorDevice {
        SimulatorDevice(id: String(item.itemID), name: item.name, runtime: item.url?.absoluteString ?? "",
                        state: rowState, isAvailable: false)
    }

    /// The entry a row names (its display name comes back as the row's name).
    public static func item(from row: SimulatorDevice) -> ClassicLoginItem? {
        guard let id = UInt32(row.id) else { return nil }
        let url: URL? = row.runtime.isEmpty ? nil : URL(string: row.runtime)
        if !row.runtime.isEmpty, url == nil { return nil }
        return ClassicLoginItem(itemID: id, name: row.name, url: url)
    }

    /// The typed command that unregisters a row's entry.
    public static func command(for row: SimulatorDevice) -> ToolCommand? {
        item(from: row).map { .unregisterClassicLoginItem(itemID: $0.itemID, url: $0.url) }
    }

    /// Where a row's entry pointed, as a path (nil: it points nowhere any more).
    public static func pointedPath(of row: SimulatorDevice) -> String? {
        item(from: row)?.url.flatMap(standardizedPath)
    }
}
