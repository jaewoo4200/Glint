import Foundation
import GlintCore
import GlintHelperKit
import Testing

@Suite struct HelperRulesTests {
    func path(_ p: String, _ kind: HelperPathKind, inode: UInt64 = 7) -> HelperPath { HelperPath(path: p, kind: kind, inode: inode) }

    @Test func appBundlesOnlyDirectlyInApplications() {
        #expect(HelperRules.check(path("/Applications/Xcode.app", .appBundle)) == nil)
        #expect(HelperRules.check(path("/Applications/Utilities/Terminal.app", .appBundle)) == nil)
        #expect(HelperRules.check(path("/Applications/Xcode.app/Contents/MacOS/Xcode", .appBundle)) != nil)
        #expect(HelperRules.check(path("/System/Applications/Mail.app", .appBundle)) != nil)
        #expect(HelperRules.check(path("/Users/me/Applications/Foo.app", .appBundle)) != nil)
        #expect(HelperRules.check(path("/Applications/../etc/passwd", .appBundle)) != nil)
        #expect(HelperRules.check(path("Applications/Foo.app", .appBundle)) != nil)
    }

    @Test func launchdPlistsOnlyInLibraryAndNeverProtectedLabels() {
        #expect(HelperRules.check(path("/Library/LaunchDaemons/com.vendor.updater.plist", .launchdPlist)) == nil)
        #expect(HelperRules.check(path("/Library/LaunchAgents/com.vendor.agent.plist", .launchdPlist)) == nil)
        #expect(HelperRules.check(path("/Library/LaunchDaemons/com.apple.foo.plist", .launchdPlist)) != nil)
        #expect(HelperRules.check(path("/Library/LaunchDaemons/com.jaewoolee.Glint.helper.plist", .launchdPlist)) != nil)
        #expect(HelperRules.check(path("/Library/LaunchDaemons/com.crowdstrike.falcon.Agent.plist", .launchdPlist)) != nil)
        #expect(HelperRules.check(path("/System/Library/LaunchDaemons/com.vendor.plist", .launchdPlist)) != nil)
        #expect(HelperRules.check(path("/Library/LaunchDaemons/sub/com.vendor.plist", .launchdPlist)) != nil)
        #expect(HelperRules.check(path("/Library/LaunchDaemons/com.vendor.txt", .launchdPlist)) != nil)
    }

    @Test func systemCachesAndLogsAreDirectChildrenOfTheirRoots() {
        #expect(HelperRules.check(path("/Library/Caches/com.vendor.cache", .systemCacheEntry)) == nil)
        #expect(HelperRules.check(path("/Library/Caches/com.vendor/sub", .systemCacheEntry)) != nil)
        #expect(HelperRules.check(path("/Library/Caches/.hidden", .systemCacheEntry)) != nil)
        #expect(HelperRules.check(path("/Library/Logs/Vendor", .systemLogEntry)) == nil)
        #expect(HelperRules.check(path("/private/var/log/asl/2026.10.01.G80.asl", .systemLogEntry)) == nil)
        #expect(HelperRules.check(path("/var/log/asl/2026.10.01.G80.asl", .systemLogEntry)) == nil)
        #expect(HelperRules.check(path("/private/var/log/asl", .systemLogEntry)) != nil)
        #expect(HelperRules.check(path("/Library/Logs/DiagnosticReports", .systemLogEntry)) != nil)
        #expect(HelperRules.check(path("/private/var/db/diagnostics/x", .systemLogEntry)) != nil)
        #expect(HelperRules.check(path("/Library/Logs/Vendor", .systemCacheEntry)) != nil)
    }

    @Test func removeAndTrashAreKindSpecific() {
        #expect(HelperRules.checkRemove(path("/Library/Caches/x", .systemCacheEntry)) == nil)
        #expect(HelperRules.checkRemove(path("/Applications/X.app", .appBundle)) != nil)
        #expect(HelperRules.checkTrash(path("/Applications/X.app", .appBundle)) == nil)
        #expect(HelperRules.checkTrash(path("/Library/Caches/x", .systemCacheEntry)) != nil)
    }

    @Test func probeMustMatchTheScan() {
        let item = path("/Library/Caches/x", .systemCacheEntry, inode: 42)
        #expect(HelperRules.check(item, probe: HelperRules.Probe(exists: true, inode: 42)) == nil)
        #expect(HelperRules.check(item, probe: HelperRules.Probe(exists: false))?.reason == "vanished")
        #expect(HelperRules.check(item, probe: HelperRules.Probe(exists: true, isSymlink: true, inode: 42)) != nil)
        #expect(HelperRules.check(item, probe: HelperRules.Probe(exists: true, inode: 43)) != nil)
        #expect(HelperRules.check(item, probe: HelperRules.Probe(exists: true, inode: 42, isRestricted: true)) != nil)
        let app = path("/Applications/X.app", .appBundle, inode: 1)
        #expect(HelperRules.check(app, probe: HelperRules.Probe(exists: true, isDirectory: false, inode: 1)) != nil)
        #expect(HelperRules.check(app, probe: HelperRules.Probe(exists: true, isDirectory: true, inode: 1)) == nil)
    }

    @Test func launchdRequestsAreSystemDaemonsWithMatchingLabels() {
        #expect(HelperRules.checkLaunchd(action: .bootout, label: "com.vendor.d", plistPath: "/Library/LaunchDaemons/com.vendor.d.plist") == nil)
        #expect(HelperRules.checkLaunchd(action: .bootout, label: "com.other", plistPath: "/Library/LaunchDaemons/com.vendor.d.plist") != nil)
        #expect(HelperRules.checkLaunchd(action: .bootout, label: "com.vendor.a", plistPath: "/Library/LaunchAgents/com.vendor.a.plist") != nil)
        #expect(HelperRules.checkLaunchd(action: .bootout, label: "com.apple.x", plistPath: "/Library/LaunchDaemons/com.apple.x.plist") != nil)
        #expect(HelperRules.checkLaunchd(action: .bootout, label: "com.vendor.d; rm -rf /", plistPath: "/Library/LaunchDaemons/com.vendor.d.plist") != nil)
    }

    @Test func listReindexAndTrashDestinationAreBounded() {
        #expect(HelperRules.checkList(directory: "/Library/Caches") == nil)
        #expect(HelperRules.checkList(directory: "/var/log") == nil)
        #expect(HelperRules.checkList(directory: "/Users/me") != nil)
        #expect(HelperRules.checkReindex(volumePath: "/") == nil)
        #expect(HelperRules.checkReindex(volumePath: "/Volumes/Backup") != nil)
        #expect(HelperRules.checkTrashDestination("/Users/me/.Trash", ownerUID: 501) == nil)
        #expect(HelperRules.checkTrashDestination("/Users/me/.Trash", ownerUID: 0) != nil)
        #expect(HelperRules.checkTrashDestination("/private/var/root/.Trash", ownerUID: 501) != nil)
        #expect(HelperRules.checkTrashDestination("/Users/me/Desktop", ownerUID: 501) != nil)
    }
}

@Suite struct HelperOperationsTests {
    @Test func removeUnlinksOnlyAllowedEntriesAndReportsBytes() throws {
        let fx = try Fixture()
        try fx.file("Library/Caches/com.vendor.cache/a.bin", bytes: 40_000, fill: 1)
        try fx.file("Library/Caches/com.vendor.cache/sub/b.bin", bytes: 40_000, fill: 2)
        try fx.file("Library/Caches/keep/c.bin", bytes: 1_000)
        try fx.symlink("Library/Caches/link", to: "keep")
        let ops = HelperOperations(root: fx.canonicalRoot, run: { _, _ in (0, "") })
        let inode = ops.probe("/Library/Caches/com.vendor.cache").inode
        let items = [
            HelperPath(path: "/Library/Caches/com.vendor.cache", kind: .systemCacheEntry, inode: inode),
            HelperPath(path: "/Library/Caches/link", kind: .systemCacheEntry, inode: ops.probe("/Library/Caches/link").inode),
            HelperPath(path: "/Library/Caches/keep", kind: .systemCacheEntry, inode: 999_999),
            HelperPath(path: "/Library/Caches/gone", kind: .systemCacheEntry, inode: 1),
            HelperPath(path: "/Library/Caches/keep", kind: .appBundle, inode: 1),
        ]
        guard case .items(let results) = ops.remove(items: items) else { Issue.record("expected items"); return }
        #expect(results.map(\.outcome) == [.done, .refused, .refused, .vanished, .refused])
        #expect(results[0].freedBytes >= 80_000)
        #expect(!fx.exists("Library/Caches/com.vendor.cache"))
        #expect(fx.exists("Library/Caches/keep/c.bin"))
        #expect(fx.exists("Library/Caches/link"))
    }

    @Test func trashMovesIntoTheUsersTrashWithAFreeName() throws {
        let fx = try Fixture()
        try fx.dir("Users/me/.Trash")
        try fx.file("Users/me/.Trash/Vendor.app/Contents/Info.plist", bytes: 10)
        try fx.file("Applications/Vendor.app/Contents/MacOS/Vendor", bytes: 5_000, fill: 3)
        try fx.file("Library/LaunchDaemons/com.vendor.d.plist", bytes: 200)
        let ops = HelperOperations(root: fx.canonicalRoot, run: { _, _ in (0, "") })
        let uid = getuid()
        let items = [
            HelperPath(path: "/Applications/Vendor.app", kind: .appBundle, inode: ops.probe("/Applications/Vendor.app").inode),
            HelperPath(path: "/Library/LaunchDaemons/com.vendor.d.plist", kind: .launchdPlist, inode: ops.probe("/Library/LaunchDaemons/com.vendor.d.plist").inode),
            HelperPath(path: "/Library/Caches/x", kind: .systemCacheEntry, inode: 1),
        ]
        guard case .items(let results) = ops.trash(items: items, ownerUID: uid, trashPath: "/Users/me/.Trash") else { Issue.record("expected items"); return }
        #expect(results.map(\.outcome) == [.done, .done, .refused])
        #expect(results[0].trashedPath == "/Users/me/.Trash/Vendor 1.app")
        #expect(results[1].trashedPath == "/Users/me/.Trash/com.vendor.d.plist")
        #expect(!fx.exists("Applications/Vendor.app"))
        #expect(fx.exists("Users/me/.Trash/Vendor 1.app/Contents/MacOS/Vendor"))
        #expect(ops.trash(items: items, ownerUID: 0, trashPath: "/Users/me/.Trash") == .refused(reason: "not a user's Trash"))
    }

    @Test func listSizesDirectChildren() throws {
        let fx = try Fixture()
        try fx.file("Library/Logs/Vendor/one.log", bytes: 30_000, fill: 1)
        try fx.file("Library/Logs/Vendor/two.log", bytes: 30_000, fill: 2)
        try fx.file("Library/Logs/flat.log", bytes: 4_096)
        try fx.file("Library/Logs/.hidden", bytes: 10)
        let ops = HelperOperations(root: fx.canonicalRoot, run: { _, _ in (0, "") })
        guard case .entries(let entries) = ops.list(directory: "/Library/Logs") else { Issue.record("expected entries"); return }
        #expect(entries.map(\.name) == ["Vendor", "flat.log"])
        #expect(entries[0].isDirectory && entries[0].allocatedBytes >= 60_000)
        #expect(!entries[1].isDirectory && entries[1].allocatedBytes >= 4_096)
        #expect(ops.list(directory: "/Users") == .refused(reason: "not a listable root"))
    }

    @Test func commandsRunFixedArgumentsAndReportFailures() {
        final class Calls: @unchecked Sendable { var list: [(String, [String])] = []; let lock = NSLock() }
        let calls = Calls()
        let ops = HelperOperations(root: "/nonexistent-root", run: { exe, args in
            calls.lock.lock(); calls.list.append((exe, args)); calls.lock.unlock()
            return exe.hasSuffix("mdutil") ? (1, "boom") : (0, "")
        })
        #expect(ops.flushDNSCache() == .ok)
        #expect(ops.reindexSpotlight(volumePath: "/") == .failed(reason: "mdutil: boom", exitStatus: 1))
        #expect(ops.reindexSpotlight(volumePath: "/Volumes/X") == .refused(reason: "only the start-up volume"))
        #expect(ops.launchd(action: .bootout, label: "com.vendor.d", plistPath: "/Library/LaunchDaemons/com.vendor.d.plist") == .refused(reason: "plist missing or not a file"))
        #expect(calls.list.map(\.0) == ["/usr/bin/dscacheutil", "/usr/bin/killall", "/usr/bin/mdutil"])
        #expect(calls.list[0].1 == ["-flushcache"] && calls.list[1].1 == ["-HUP", "mDNSResponder"] && calls.list[2].1 == ["-E", "/"])
    }
}
