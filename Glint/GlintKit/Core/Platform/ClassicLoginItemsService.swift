// GlintCore platform · ClassicLoginItemsService: the session login-item list (System Settings › General › Login
// Items › "Open at Login") through LaunchServices' LSSharedFileList.
//
// The API is deprecated since macOS 10.11 and still answers on macOS 26 (measured 2026-10-27 on this Mac: 12 items,
// names and resolved URLs; two stale entries with no URL). Calling it directly would be a deprecation warning, and the
// package treats warnings as errors, so the five functions and the list-type constant are bound with dlsym at first
// use. Reading is harmless; `remove` unregisters the item (the app stays) and is refused in a test process.
import CoreFoundation
import Darwin
import Foundation

public struct ClassicLoginItemsService: ClassicLoginItemAccess {
    private typealias CreateFn = @convention(c) (CFAllocator?, CFString, CFTypeRef?) -> UnsafeMutableRawPointer?
    private typealias SnapshotFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt32>?) -> UnsafeMutableRawPointer?
    private typealias NameFn = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
    private typealias URLFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> UnsafeMutableRawPointer?
    private typealias IDFn = @convention(c) (UnsafeMutableRawPointer) -> UInt32
    private typealias RemoveFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> OSStatus

    private struct API: @unchecked Sendable {
        let create: CreateFn
        let snapshot: SnapshotFn
        let displayName: NameFn
        let resolvedURL: URLFn
        let itemID: IDFn
        let remove: RemoveFn
        let sessionLoginItems: CFString
    }

    private static let api: API? = load()

    private static func load() -> API? {
        guard let handle = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY | RTLD_NOLOAD)
            ?? dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY) else { return nil }
        func symbol<T>(_ name: String, _: T.Type) -> T? {
            guard let p = dlsym(handle, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard let create = symbol("LSSharedFileListCreate", CreateFn.self),
              let snapshot = symbol("LSSharedFileListCopySnapshot", SnapshotFn.self),
              let displayName = symbol("LSSharedFileListItemCopyDisplayName", NameFn.self),
              let resolvedURL = symbol("LSSharedFileListItemCopyResolvedURL", URLFn.self),
              let itemID = symbol("LSSharedFileListItemGetID", IDFn.self),
              let remove = symbol("LSSharedFileListItemRemove", RemoveFn.self),
              let typeSymbol = dlsym(handle, "kLSSharedFileListSessionLoginItems") else { return nil }
        // The symbol is `const CFStringRef kLSSharedFileListSessionLoginItems`: a pointer to the string reference.
        let typeRef = typeSymbol.load(as: UnsafeRawPointer.self)
        let listType = Unmanaged<CFString>.fromOpaque(typeRef).takeUnretainedValue()
        return API(create: create, snapshot: snapshot, displayName: displayName, resolvedURL: resolvedURL, itemID: itemID,
                   remove: remove, sessionLoginItems: listType)
    }

    public init() {}

    /// Available on this macOS (the functions bound).
    public static var isAvailable: Bool { api != nil }

    static let createCommand = "LSSharedFileListCreate"
    static let snapshotCommand = "LSSharedFileListCopySnapshot"
    static let removeCommand = "LSSharedFileListItemRemove"
    /// The status of a call that gave nothing back (the functions report no error code for that).
    static let unavailableStatus: Int32 = -1

    /// nil when the functions are not there, the list cannot be created or LaunchServices gives no snapshot: a list
    /// that could not be read is never reported as an empty one.
    public func list() -> [ClassicLoginItem]? {
        guard let api = Self.api, let list = api.create(nil, api.sessionLoginItems, nil) else { return nil }
        defer { Unmanaged<AnyObject>.fromOpaque(list).release() }
        return Self.withEntries(in: list, api: api) { entries in entries?.map(\.item) }
    }

    /// The entry is found by id on a fresh snapshot and unregistered only when the URL it resolves to there passes
    /// `accepting`, so a list that changed since the scan cannot unregister a different entry. Refused in a test
    /// process.
    public func remove(_ item: ClassicLoginItem, accepting: (URL?) -> Bool) -> Result<Void, GlintError> {
        guard !EngineEnvironment.isRunningTests else {
            return .failure(.permissionDenied(path: item.name, posixCode: EPERM))
        }
        guard let api = Self.api, let list = api.create(nil, api.sessionLoginItems, nil) else {
            return .failure(.toolFailed(command: Self.createCommand, status: Self.unavailableStatus, stderr: "unavailable"))
        }
        defer { Unmanaged<AnyObject>.fromOpaque(list).release() }
        // The item reference belongs to the snapshot: the match and the remove both happen while it is alive.
        return Self.withEntries(in: list, api: api) { entries in
            guard let entries else {
                return .failure(.toolFailed(command: Self.snapshotCommand, status: Self.unavailableStatus, stderr: "unavailable"))
            }
            guard let match = entries.first(where: { $0.item.itemID == item.itemID && accepting($0.item.url) }) else {
                return .failure(.notFound(path: item.name))
            }
            let status = api.remove(list, match.ref)
            guard status == noErr else {
                return .failure(.toolFailed(command: Self.removeCommand, status: status, stderr: item.name))
            }
            Log.dispose.notice("classic login item unregistered: \(item.name, privacy: .private)")
            return .success(())
        }
    }

    private typealias Entry = (item: ClassicLoginItem, ref: UnsafeMutableRawPointer)

    /// Runs `body` with one snapshot's entries and their live item references, or with nil when LaunchServices gives
    /// no snapshot. The references are owned by the snapshot array, which stays alive until `body` returns: they
    /// must not leave it.
    private static func withEntries<R>(in list: UnsafeMutableRawPointer, api: API, _ body: ([Entry]?) -> R) -> R {
        var seed: UInt32 = 0
        guard let snapshotRef = api.snapshot(list, &seed) else {
            Log.scan.error("classic login items: \(Self.snapshotCommand, privacy: .private) gave no snapshot")
            return body(nil)
        }
        let snapshot = Unmanaged<CFArray>.fromOpaque(snapshotRef).takeRetainedValue() as NSArray
        return withExtendedLifetime(snapshot) {
            var entries: [Entry] = []
            for element in snapshot {
                let ref = Unmanaged.passUnretained(element as AnyObject).toOpaque()
                let name = api.displayName(ref).map { Unmanaged<CFString>.fromOpaque($0).takeRetainedValue() as String } ?? ""
                let url = api.resolvedURL(ref, 0, nil).map { Unmanaged<CFURL>.fromOpaque($0).takeRetainedValue() as URL }
                entries.append((ClassicLoginItem(itemID: api.itemID(ref), name: name, url: url), ref))
            }
            return body(entries)
        }
    }
}
