import Foundation
import GlintCore
import Testing

@Suite struct ServicesTests {
    @Test func volumeServiceListsTheStartupDisk() async throws {
        let targets = await VolumeService().scanTargets()
        let root = try #require(targets.first { $0.isRootFileSystem })
        #expect(root.url.path(percentEncoded: false) == "/")
        #expect(root.identity?.fsTypeName == "apfs")
        #expect(root.deletion == .allowed)
        let usage = try #require(root.usage)
        #expect(usage.total > 0 && usage.available > 0 && usage.availableImportant >= usage.available)
        #expect(usage.used + usage.purgeable + usage.free == usage.total)
        #expect(targets.allSatisfy { !$0.name.isEmpty })
    }

    @Test func permissionProbeClassifiesPaths() async throws {
        let fx = try Fixture()
        let service = PermissionService(environment: fx.environment())
        try fx.file("home/readable.txt")
        #expect(await service.access(to: fx.root.appending(path: "home/readable.txt")) == .readable)
        #expect(await service.access(to: fx.root.appending(path: "home/missing")) == .absent)
        #expect(await service.fullDiskAccess() == .unknown)
        try fx.file("system/Library/Preferences/com.apple.TimeMachine.plist")
        try fx.dir("home/.Trash")
        #expect(await service.fullDiskAccess() == .unknown)
        try fx.dir("home/Library/Mail")
        #expect(await service.fullDiskAccess() == .granted)
    }

    @Test func permissionProbeDoesNotTrustLinks() async throws {
        let fx = try Fixture()
        try fx.dir("home/alias")
        try fx.symlink("home/Library/Mail", to: "../alias")
        let service = PermissionService(environment: fx.environment())
        #expect(await service.fullDiskAccess() == .unknown)
    }
}
