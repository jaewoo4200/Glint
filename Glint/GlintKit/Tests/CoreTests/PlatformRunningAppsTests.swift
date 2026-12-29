import Darwin
import Foundation
import GlintCore
import Testing

@Suite struct PlatformRunningAppsTests {
    static let ownName = ProcessInfo.processInfo.processName

    @Test func findsTheCurrentProcessByExecutableName() async {
        let service = RunningAppsService(excludingOwnProcess: false)
        let owner = await service.runningOwner(matching: OwnerHint(executableNames: [Self.ownName.uppercased()]))
        #expect(owner?.lowercased() == Self.ownName.lowercased())
    }

    @Test func processSnapshotContainsThisProcess() throws {
        let me = try #require(RunningAppsService.currentProcesses().first { $0.pid == getpid() })
        #expect(me.executableName == Self.ownName)
        #expect(me.path?.hasSuffix("/" + Self.ownName) == true)
        // Our own pid is skipped when excluded, whatever else is running under the same name.
        #expect(RunningAppsService.bestProcess(named: [Self.ownName], in: [me], excluding: getpid()) == nil)
        #expect(RunningAppsService.bestProcess(named: [Self.ownName], in: [me], excluding: nil) == Self.ownName)
    }

    @Test func nonsenseBundleIDIsNotRunning() async {
        let hint = OwnerHint(bundleIDs: ["com.jaewoolee.glint.nonexistent.\(UUID().uuidString.lowercased())"])
        #expect(await RunningAppsService().runningOwner(matching: hint) == nil)
        #expect(await RunningAppsService().runningOwner(matching: OwnerHint()) == nil)
    }

    @Test func matchingRanksBundleIDOverNameOverVendor() {
        let apps = [
            RunningAppsService.AppSnapshot(pid: 10, bundleID: "com.google.drivefs", localizedName: "Google Drive",
                                           executableName: "Google Drive"),
            RunningAppsService.AppSnapshot(pid: 20, bundleID: "com.google.Chrome.helper", localizedName: "Google Chrome Helper",
                                           executableName: "Google Chrome Helper"),
            RunningAppsService.AppSnapshot(pid: 30, bundleID: "com.example.Editor", localizedName: "Editor",
                                           executableName: "editor-bin"),
        ]
        func best(_ hint: OwnerHint, excluding pid: pid_t? = nil) -> String? {
            RunningAppsService.bestApp(matching: hint, in: apps, excluding: pid)
        }
        // Prefix: a helper of the hinted bundle beats a vendor-only match.
        #expect(best(OwnerHint(bundleIDs: ["com.google.chrome"], vendorComponent: "Google")) == "Google Chrome Helper")
        // Vendor component alone: the second reverse-DNS component, case-insensitive; lowest pid wins the tie.
        #expect(best(OwnerHint(vendorComponent: "GOOGLE")) == "Google Drive")
        #expect(best(OwnerHint(vendorComponent: "example")) == "Editor")
        #expect(best(OwnerHint(vendorComponent: "com")) == nil)
        // Exact bundle ID, app name and executable name, all case-insensitive.
        #expect(best(OwnerHint(bundleIDs: ["COM.EXAMPLE.EDITOR"])) == "Editor")
        #expect(best(OwnerHint(appNames: ["editor"])) == "Editor")
        #expect(best(OwnerHint(executableNames: ["EDITOR-BIN"])) == "Editor")
        // "com.google" is not a prefix match of "com.googlex.app" (component boundary).
        #expect(RunningAppsService.bestApp(matching: OwnerHint(bundleIDs: ["com.google"]),
                                           in: [.init(pid: 1, bundleID: "com.googlex.app", localizedName: "X", executableName: "x")],
                                           excluding: nil) == nil)
        // The excluded pid is never the owner.
        #expect(best(OwnerHint(bundleIDs: ["com.example.editor"]), excluding: 30) == nil)
    }
}
