import Darwin
import Foundation
import GlintCore
import Testing

@Suite struct SafetyPolicyTests {
    private func makePolicy(_ fx: Fixture) throws -> SafetyPolicy {
        try fx.dir("home/Library/Caches/com.example.app")
        try fx.file("home/Library/Caches/com.example.app/blob.bin", bytes: 4096)
        try fx.dir("home/Library/Keychains")
        try fx.file("home/Documents/thesis.txt", bytes: 100)
        return SafetyPolicy(environment: fx.environment(),
                            catalog: RootCatalog(junkRoots: ["userCaches": ["~/Library/Caches"]]))
    }

    @Test func makesCacheRootAndAdmitsChild() throws {
        let fx = try Fixture()
        let policy = try makePolicy(fx)
        let root = try policy.makeRoot(.junk(category: "userCaches", specIndex: 0)).get()
        #expect(root.canonicalPath == fx.canonicalRoot + "/home/Library/Caches")
        #expect(root.redirectedTo == nil)
        #expect(root.fingerprint.isDirectory)
        #expect(root.volume.fsTypeName == "apfs")
        #expect(root.id == "junk.userCaches.0")

        let child = fx.root.appending(path: "home/Library/Caches/com.example.app")
        let candidate = try policy.admit(child, root: root, origin: .junk(category: "userCaches"),
                                         disposal: .removePermanently, ignore: .empty()).get()
        #expect(candidate.relativeComponents == ["com.example.app"])
        #expect(candidate.id == root.canonicalPath + "/com.example.app")
        #expect(candidate.needsAdmin == false)
        #expect(candidate.cloud == .local)

        // Revalidate agrees while nothing changed; a new file inside a directory does not change its identity.
        let fp = try policy.revalidate(candidate, ignore: .empty()).get()
        #expect(fp.inode == candidate.fingerprint.inode)
    }

    @Test func refusesRootItselfOutsideAndSymlinkedPaths() throws {
        let fx = try Fixture()
        let policy = try makePolicy(fx)
        let root = try policy.makeRoot(.junk(category: "userCaches", specIndex: 0)).get()
        try fx.symlink("home/Library/Caches/escape", to: "../../Documents")
        try fx.symlink("home/Library/Caches/com.example.app/link", to: "../../../Documents/thesis.txt")

        if case .success = policy.admit(fx.root.appending(path: "home/Library/Caches"), root: root,
                                        origin: .junk(category: "userCaches"), disposal: .removePermanently,
                                        ignore: .empty()) { Issue.record("root admitted") }
        if case .success = policy.admit(fx.root.appending(path: "home/Documents/thesis.txt"), root: root,
                                        origin: .junk(category: "userCaches"), disposal: .removePermanently,
                                        ignore: .empty()) { Issue.record("outside path admitted") }
        // A symlinked directory in the middle of the path is refused by the kernel (O_NOFOLLOW_ANY).
        if case .success = policy.admit(fx.root.appending(path: "home/Library/Caches/escape/thesis.txt"), root: root,
                                        origin: .junk(category: "userCaches"), disposal: .removePermanently,
                                        ignore: .empty()) { Issue.record("path through symlink admitted") }
        // The symlink itself as a leaf is a fine candidate (unlinking it removes only the link).
        let link = try policy.admit(fx.root.appending(path: "home/Library/Caches/com.example.app/link"), root: root,
                                    origin: .junk(category: "userCaches"), disposal: .removePermanently,
                                    ignore: .empty()).get()
        #expect(link.fingerprint.isSymlink)
    }

    @Test func refusesDenyListedAndIgnoredItems() throws {
        let fx = try Fixture()
        let policy = try makePolicy(fx)
        let libraryRoot = try policy.makeRoot(.library(.userLibrary)).get()
        let keychains = fx.root.appending(path: "home/Library/Keychains")
        switch policy.admit(keychains, root: libraryRoot, origin: .diskMap, disposal: .moveToTrash, ignore: .empty()) {
        case .success: Issue.record("Keychains admitted")
        case .failure(let r):
            if case .denylisted = r {} else { Issue.record("wrong refusal \(r)") }
        }
        // ~/Library/Caches is an exact-protected folder: itself refused, its children allowed.
        switch policy.admit(fx.root.appending(path: "home/Library/Caches"), root: libraryRoot, origin: .diskMap,
                            disposal: .moveToTrash, ignore: .empty()) {
        case .success: Issue.record("Caches folder admitted")
        case .failure(let r):
            if case .protectedUserData = r {} else { Issue.record("wrong refusal \(r)") }
        }
        // ~/Library itself contains protected subtrees: refused with containsProtected when offered as a child of ~.
        let homeRoot = try policy.makeRoot(.diskMapHome).get()
        switch policy.admit(fx.root.appending(path: "home/Library"), root: homeRoot, origin: .diskMap,
                            disposal: .moveToTrash, ignore: .empty()) {
        case .success: Issue.record("~/Library admitted")
        case .failure(let r):
            if case .protectedUserData = r {} else if case .containsProtected = r {} else { Issue.record("wrong refusal \(r)") }
        }
        // Ignore list: the item and anything containing it.
        let rule = IgnoreRule(addedFrom: .cleanup, target: .path(fx.canonicalRoot + "/home/Library/Caches/com.example.app/blob.bin"))
        let ignore = IgnoreMatcher(rules: [rule], loadedAt: Date())
        let cacheRoot = try policy.makeRoot(.junk(category: "userCaches", specIndex: 0)).get()
        switch policy.admit(fx.root.appending(path: "home/Library/Caches/com.example.app"), root: cacheRoot,
                            origin: .junk(category: "userCaches"), disposal: .removePermanently, ignore: ignore) {
        case .success: Issue.record("folder containing an ignored file admitted")
        case .failure(let r):
            if case .containsIgnored = r {} else { Issue.record("wrong refusal \(r)") }
        }
    }

    @Test func revalidateDetectsReplacementAndVanishing() throws {
        let fx = try Fixture()
        let policy = try makePolicy(fx)
        let root = try policy.makeRoot(.junk(category: "userCaches", specIndex: 0)).get()
        let blob = fx.root.appending(path: "home/Library/Caches/com.example.app/blob.bin")
        let candidate = try policy.admit(blob, root: root, origin: .junk(category: "userCaches"),
                                         disposal: .removePermanently, ignore: .empty()).get()
        // Replace the file with another (new inode): refused as changed.
        try FileManager.default.removeItem(at: blob)
        try fx.file("home/Library/Caches/com.example.app/blob.bin", bytes: 4096)
        switch policy.revalidate(candidate, ignore: .empty()) {
        case .success: Issue.record("replaced file passed revalidation")
        case .failure(let r):
            if case .changed = r {} else { Issue.record("wrong refusal \(r)") }
        }
        try FileManager.default.removeItem(at: blob)
        switch policy.revalidate(candidate, ignore: .empty()) {
        case .success: Issue.record("vanished file passed revalidation")
        case .failure(let r): #expect(r == .vanished)
        }
    }

    @Test func rootRedirectionIsReportedAndSystemRootsRefused() throws {
        let fx = try Fixture()
        try fx.dir("home/RealCaches/x")
        try FileManager.default.createDirectory(at: fx.root.appending(path: "home/Library"), withIntermediateDirectories: true)
        try fx.symlink("home/Library/Caches", to: "../RealCaches")
        let policy = SafetyPolicy(environment: fx.environment(),
                                  catalog: RootCatalog(junkRoots: ["userCaches": ["~/Library/Caches"],
                                                                   "sys": ["/System/Library/Caches"]]))
        let root = try policy.makeRoot(.junk(category: "userCaches", specIndex: 0)).get()
        #expect(root.redirectedTo == fx.canonicalRoot + "/home/RealCaches")
        #expect(root.canonicalPath == fx.canonicalRoot + "/home/RealCaches")
        // Outside the fixture (and under /System): refused by the test guard before anything opens.
        if case .success = policy.makeRoot(.junk(category: "sys", specIndex: 0)) { Issue.record("/System root made") }
    }

    @Test func fixtureGuardRefusesRealHome() throws {
        let fx = try Fixture()
        let policy = SafetyPolicy(environment: fx.environment())
        let env = fx.environment()
        #expect(env.refusal(forRoot: NSHomeDirectory()) == .outsideTestFixture)
        #expect(env.refusal(forRoot: fx.root.path(percentEncoded: false)) == nil)
        #expect(policy.hardDeny.contains { $0.path == env.homePath + "/Library/Keychains" })
    }
}

@Suite struct DenyScopeTests {
    /// The scoped (fast) matcher must agree with the full matcher on every path of a synthetic tree.
    @Test func scopedMatchingAgreesWithFullMatching() throws {
        let fx = try Fixture()
        try fx.dir("home")
        let policy = SafetyPolicy(environment: fx.environment())
        let home = fx.environment().homePath
        let names = ["Library", "Documents", "Keychains", "Containers", "com.apple.mail", "com.vendor.app", "Data",
                     "Caches", "Mail Downloads", "Photos Library.photoslibrary", "x", ".ssh", "Mobile Documents", "Cookies"]
        var mismatches: [String] = []
        func check(_ dirPath: String, _ scope: SafetyPolicy.DenyScope, depth: Int) {
            guard depth < 4 else { return }
            for n in names {
                let childPath = dirPath + "/" + n
                let fast = policy.denyMatch(child: n, in: scope, parentPath: dirPath, diskMap: true)
                let full = policy.denyMatch(forPath: childPath, diskMap: true)
                let fastReason = fast.match?.reason, fullReason = full?.reason
                let fastKind = fast.match?.match, fullKind = full?.match
                if fastReason != fullReason || fastKind != fullKind {
                    mismatches.append("\(childPath): fast \(String(describing: fast.match)) vs full \(String(describing: full))")
                }
                check(childPath, fast.childScope, depth: depth + 1)
            }
        }
        check(home, policy.denyScope(forDirectory: home, diskMap: true), depth: 0)
        #expect(mismatches.isEmpty, "\(mismatches.prefix(5))")
    }
}

@Suite struct RegisteredVolumeTests {
    private func target(_ fx: Fixture, name: String, uuid: String, deletion: VolumeDeletionPolicy) throws -> ScanTarget {
        let url = try fx.dir("volumes/\(name)")
        let identity = VolumeIdentity(fsid: 1, volumeUUID: uuid, mountedFrom: "/dev/disk9s1", fsTypeName: "apfs",
                                      creationDate: nil, ignoresOwnership: false)
        return ScanTarget(id: uuid, root: .volume(url), url: url, name: name, isInternal: false, isRemovable: true,
                          isNetwork: false, isReadOnly: false, isRootFileSystem: false, identity: identity, deletion: deletion)
    }

    @Test func volumeRootsFollowRegistrationAndPolicy() throws {
        let fx = try Fixture()
        try fx.dir("home")
        let policy = SafetyPolicy(environment: fx.environment())
        let ssd = try target(fx, name: "SSD", uuid: "AAAA-1", deletion: .allowed)
        let tm = try target(fx, name: "TimeMachine", uuid: "BBBB-2", deletion: .viewOnly(.timeMachine))
        try fx.file("volumes/SSD/.Trashes/\(getuid())/old.zip", bytes: 4096)
        try fx.file("volumes/SSD/Movies/clip.mov", bytes: 4096)
        try fx.file("volumes/SSD/Library/Preferences/x.plist", bytes: 100)

        // Before registration: unknown volume.
        #expect(policy.makeRoot(.diskMapVolume(volumeUUID: "AAAA-1")).isFailure)
        policy.registerVolumes([ssd, tm])
        #expect(policy.writableVolumes.map(\.uuid) == ["AAAA-1"])

        let root = try policy.makeRoot(.diskMapVolume(volumeUUID: "AAAA-1")).get()
        #expect(root.canonicalPath == fx.canonicalRoot + "/volumes/SSD")
        // The volume's own Library is denied by the per-volume list; Movies/clip.mov is fine.
        if case .success = policy.admit(fx.root.appending(path: "volumes/SSD/Library/Preferences/x.plist"), root: root,
                                        origin: .diskMap, disposal: .moveToTrash, ignore: .empty()) {
            Issue.record("volume Library admitted")
        }
        #expect((try? policy.admit(fx.root.appending(path: "volumes/SSD/Movies/clip.mov"), root: root, origin: .diskMap,
                                   disposal: .moveToTrash, ignore: .empty()).get()) != nil)

        let trash = try policy.makeRoot(.volumeTrash(volumeUUID: "AAAA-1")).get()
        #expect(trash.canonicalPath == fx.canonicalRoot + "/volumes/SSD/.Trashes/\(getuid())")
        #expect((try? policy.admit(fx.root.appending(path: "volumes/SSD/.Trashes/\(getuid())/old.zip"), root: trash,
                                   origin: .junk(category: "volumeTrash"), disposal: .removePermanently, ignore: .empty()).get()) != nil)

        // View-only volumes are refused as roots of any kind.
        if case .failure(let r) = policy.makeRoot(.diskMapVolume(volumeUUID: "BBBB-2")) { #expect(r == .viewOnlyVolume) } else { Issue.record("TM root made") }
        if case .failure(let r) = policy.makeRoot(.volumeTrash(volumeUUID: "BBBB-2")) { #expect(r == .viewOnlyVolume) } else { Issue.record("TM trash root made") }
    }

    @Test func volumeTrashCategoryScansRegisteredVolumes() async throws {
        let fx = try Fixture()
        try fx.dir("home")
        let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: GlintJunkCatalog.catalog.rootCatalog))
        let ssd = try target(fx, name: "SSD", uuid: "AAAA-1", deletion: .allowed)
        try fx.file("volumes/SSD/.Trashes/\(getuid())/gone.dmg", bytes: 8192)
        policy.registerVolumes([ssd])
        let scanner = JunkScanner(catalog: GlintJunkCatalog.catalog, policy: policy)
        var result: JunkCategoryResult?
        for await event in scanner.scan(JunkScanRequest(categories: ["volumeTrash"], ignore: .empty(), fullDiskAccess: .granted)) {
            if case .categoryFinished(let r) = event { result = r }
        }
        let r = try #require(result)
        #expect(r.items.map(\.displayName) == ["gone.dmg"])
        #expect(r.items[0].candidate.mustRemovePermanently)
        #expect(r.items[0].isSmartSelected == false)   // opt-in only
    }
}

extension Result {
    var isFailure: Bool { if case .failure = self { true } else { false } }
}
