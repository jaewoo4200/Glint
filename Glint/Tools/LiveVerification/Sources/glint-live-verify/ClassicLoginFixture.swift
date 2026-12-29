import CoreFoundation
import Darwin
import Foundation
import GlintCore

// The only registration this verifier creates. Holds the +1 item reference for cleanup, so even a failed assertion
// removes only the exact item this call inserted. Never removes another user's existing login entry.
@MainActor final class ClassicLoginFixture {
    typealias Create = @convention(c) (CFAllocator?, CFString, CFTypeRef?) -> UnsafeMutableRawPointer?
    typealias Insert = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, CFString?, UnsafeMutableRawPointer?,
                                      CFURL, CFDictionary?, CFArray?) -> UnsafeMutableRawPointer?
    typealias Remove = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32
    let list: UnsafeMutableRawPointer
    let item: UnsafeMutableRawPointer
    let remove: Remove
    var removed = false

    init(url: URL, name: String) throws {
        guard let handle = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY) else {
            throw Failure("CoreServices unavailable")
        }
        // Keep the image loaded for the lifetime of these function pointers.
        func bind<T>(_ symbol: String, _: T.Type) throws -> T {
            guard let p = dlsym(handle, symbol) else { throw Failure("missing \(symbol)") }
            return unsafeBitCast(p, to: T.self)
        }
        let create = try bind("LSSharedFileListCreate", Create.self)
        let insert = try bind("LSSharedFileListInsertItemURL", Insert.self)
        remove = try bind("LSSharedFileListItemRemove", Remove.self)
        guard let type = dlsym(handle, "kLSSharedFileListSessionLoginItems"),
              let last = dlsym(handle, "kLSSharedFileListItemLast") else { throw Failure("list constants unavailable") }
        let listType = Unmanaged<CFString>.fromOpaque(type.load(as: UnsafeRawPointer.self)).takeUnretainedValue()
        guard let list = create(nil, listType, nil) else { throw Failure("fixture login list creation failed") }
        guard let item = insert(list, last.load(as: UnsafeMutableRawPointer.self), name as CFString, nil, url as CFURL, nil, nil) else {
            Unmanaged<AnyObject>.fromOpaque(list).release()
            throw Failure("fixture login item insertion failed")
        }
        self.list = list
        self.item = item
    }

    func cleanup() throws {
        guard !removed else { return }
        let status = remove(list, item)
        guard status == 0 else { throw Failure("fixture login item cleanup failed: \(status)") }
        removed = true
    }

    isolated deinit {
        // Explicit cleanup reports failures; this is a final exact-reference fallback only.
        if !removed { _ = remove(list, item) }
        Unmanaged<AnyObject>.fromOpaque(item).release()
        Unmanaged<AnyObject>.fromOpaque(list).release()
    }
}

extension Verification {
    func classicLoginItem() async {
        await check("classic login entry follows Trash and is unregistered") {
            let bundle = home.appending(path: "cache/GlintLoginFixture-\(token).app")
            try fm.createDirectory(at: bundle.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
            try fm.copyItem(at: child, to: bundle.appending(path: "Contents/MacOS/GlintFixtureChild"))
            let info: [String: Any] = ["CFBundleIdentifier": "net.glintfixture.login.\(token)",
                "CFBundleExecutable": "GlintFixtureChild", "CFBundleName": "Glint Login Fixture", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: bundle.appending(path: "Contents/Info.plist"), options: .withoutOverwriting)
            let fixture = try ClassicLoginFixture(url: bundle, name: "Glint fixture \(token)")
            defer {
                do { try fixture.cleanup() }
                catch { record("classic login fixture cleanup", "FAIL", String(describing: error)) }
            }
            let service = ClassicLoginItemsService()
            guard let entry = service.list()?.first(where: {
                $0.url.map { EngineEnvironment.normalized($0.path) } == EngineEnvironment.normalized(bundle.path)
            }) else {
                throw Failure("created entry not found by its unique fixture URL")
            }
            let c = try candidate(bundle, method: .moveToTrash)
            let moved = try await execute(c)
            rememberTrash(moved, inode: c.fingerprint.inode)
            guard moved.outcome == .trashed, let destination = moved.trashedPath else { throw Failure("fixture app did not reach Trash") }
            let resolved = service.list()?.first { $0.itemID == entry.itemID }?.url
            let empty = await disposal.plan([], module: .applications, settings: .init())
            let plan = UninstallPlan(runID: empty.runID, mode: .uninstall, selections: [], toQuit: [], bootouts: [],
                                     privileged: [], userDisposal: empty, receiptsToForget: [], estimatedBytes: 0,
                                     loginItems: [UninstallLoginItem(appID: bundle.path, item: entry)])
            let results = await UninstallLoginItems.unregister(plan, moved: [bundle.path: [URL(filePath: destination)]],
                                                               skipped: [], classic: service, log: log, now: { Date() })
            try require(results.map(\.outcome) == [.unregistered], "production unregister step did not succeed")
            guard let remaining = service.list() else { throw Failure("could not verify login list after removal") }
            try require(!remaining.contains { $0.itemID == entry.itemID }, "fixture login entry remains")
            fixture.removed = true
            try await restoreLogged(bundle)
            try require(try inode(bundle) == c.fingerprint.inode, "fixture app inode changed on restore")
            return "only newly inserted login item removed by production uninstall step; resolved target after Trash: \(resolved == nil ? "unresolved" : "resolved"); fixture app restored"
        }
    }
}
