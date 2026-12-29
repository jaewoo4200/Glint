import Darwin
import Foundation
@testable import GlintCore
import Testing

/// ToolRunner: parsers over fixtures, the test-process refusal, argument validation, and read-only live calls.
/// Nothing here starts a destructive command: every `run` either refuses before spawning or targets an item that does
/// not exist, which the re-list drops before anything runs.
@Suite struct ToolRunnerTests {
    static let hasXcrun = FileManager.default.isExecutableFile(atPath: ToolRunner.Executables.xcrun)

    // MARK: simctl

    static let devicesJSON = """
    {
      "devices" : {
        "com.apple.CoreSimulator.SimRuntime.iOS-17-2" : [
          {
            "dataPath" : "/Users/me/Library/Developer/CoreSimulator/Devices/0F6D1E4B-5C0B-4E0A-9C55-6E8E6B1A2B3C/data",
            "dataPathSize" : 1048576,
            "logPath" : "/Users/me/Library/Logs/CoreSimulator/0F6D1E4B-5C0B-4E0A-9C55-6E8E6B1A2B3C",
            "logPathSize" : 4096,
            "udid" : "0F6D1E4B-5C0B-4E0A-9C55-6E8E6B1A2B3C",
            "isAvailable" : false,
            "availabilityError" : "runtime profile not found using \\"System\\" match policy",
            "deviceTypeIdentifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-15",
            "state" : "Shutdown",
            "name" : "iPhone 15"
          }
        ],
        "com.apple.CoreSimulator.SimRuntime.iOS-26-0" : [
          {
            "udid" : "A1B2C3D4-0000-4000-8000-000000000001",
            "isAvailable" : true,
            "deviceTypeIdentifier" : "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro",
            "state" : "Booted",
            "name" : "iPhone 17 Pro"
          },
          {
            "udid" : "A1B2C3D4-0000-4000-8000-000000000002",
            "isAvailable" : true,
            "state" : "Shutdown",
            "name" : "iPad Air"
          }
        ],
        "com.apple.CoreSimulator.SimRuntime.watchOS-10-0" : [

        ]
      }
    }
    """

    @Test func parsesSimctlDeviceList() throws {
        let rows = try ToolOutputParser.simctlDevices(Data(Self.devicesJSON.utf8))
        #expect(rows.count == 3)
        let unavailable = rows.filter { !$0.device.isAvailable }
        #expect(unavailable.count == 1)
        let old = try #require(unavailable.first)
        #expect(old.device == SimulatorDevice(id: "0F6D1E4B-5C0B-4E0A-9C55-6E8E6B1A2B3C", name: "iPhone 15",
                                              runtime: "com.apple.CoreSimulator.SimRuntime.iOS-17-2",
                                              state: "Shutdown", isAvailable: false))
        #expect(old.dataBytes == ByteCount(1_048_576 + 4096))
        let booted = try #require(rows.first { $0.device.id == "A1B2C3D4-0000-4000-8000-000000000001" })
        #expect(booted.device.state == "Booted" && booted.device.isAvailable && booted.dataBytes == nil)
        #expect(ToolOutputParser.runtimeDisplayName(old.device.runtime) == "iOS 17.2")
    }

    @Test func parsesLegacyAvailabilityAndBannerBeforeJSON() throws {
        let text = """
        Using Previews Device Set: '/Users/me/Library/Developer/Xcode/UserData/Previews/Simulator Devices'
        { "devices" : { "com.apple.CoreSimulator.SimRuntime.iOS-12-4" : [
          { "udid" : "11111111-2222-4333-8444-555555555555", "availability" : "(unavailable, runtime profile not found)",
            "state" : "Shutdown", "name" : "iPhone XS" },
          { "udid" : "11111111-2222-4333-8444-666666666666", "availability" : "(available)",
            "state" : "Shutdown", "name" : "iPhone 8" } ] } }
        """
        let rows = try ToolOutputParser.simctlDevices(Data(text.utf8))
        #expect(rows.map(\.device.isAvailable) == [true, false])   // sorted by name: "iPhone 8" < "iPhone XS"
    }

    @Test func rejectsUnparseableDeviceList() {
        #expect(throws: GlintError.self) { try ToolOutputParser.simctlDevices(Data("not json".utf8)) }
        #expect(throws: GlintError.self) { try ToolOutputParser.simctlDevices(Data(#"{"runtimes": []}"#.utf8)) }
    }

    static let runtimesJSON = """
    {
      "5B6A7C8D-1111-4222-8333-944455566677" : {
        "build" : "21C62",
        "deletable" : true,
        "identifier" : "5B6A7C8D-1111-4222-8333-944455566677",
        "kind" : "Disk Image",
        "lastUsedAt" : "2026-09-30T08:12:44Z",
        "mountPath" : "/Library/Developer/CoreSimulator/Volumes/iOS_21C62",
        "path" : "/Library/Developer/CoreSimulator/Images/5B6A7C8D-1111-4222-8333-944455566677.dmg",
        "platformIdentifier" : "com.apple.platform.iphonesimulator",
        "runtimeBundlePath" : "/Library/Developer/CoreSimulator/Volumes/iOS_21C62/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 17.2.simruntime",
        "runtimeIdentifier" : "com.apple.CoreSimulator.SimRuntime.iOS-17-2",
        "signatureState" : "Verified",
        "sizeBytes" : 7489234123,
        "state" : "Ready",
        "version" : "17.2"
      },
      "9E8D7C6B-2222-4333-8444-A55566677788" : {
        "build" : "20R362",
        "deletable" : true,
        "identifier" : "9E8D7C6B-2222-4333-8444-A55566677788",
        "kind" : "Disk Image",
        "platformIdentifier" : "com.apple.platform.watchsimulator",
        "runtimeIdentifier" : "com.apple.CoreSimulator.SimRuntime.watchOS-9-4",
        "sizeBytes" : 3221225472,
        "state" : "Unusable",
        "unusableReason" : 3,
        "version" : "9.4"
      },
      "00000000-AAAA-4BBB-8CCC-DDDDDDDDDDDD" : {
        "deletable" : false,
        "identifier" : "00000000-AAAA-4BBB-8CCC-DDDDDDDDDDDD",
        "runtimeIdentifier" : "com.apple.CoreSimulator.SimRuntime.xrOS-2-0",
        "state" : "Unusable",
        "version" : "2.0"
      }
    }
    """

    @Test func parsesRuntimeList() throws {
        let rows = try ToolOutputParser.simctlRuntimes(Data(Self.runtimesJSON.utf8))
        #expect(rows.count == 3)
        let ready = try #require(rows.first { $0.device.id == "5B6A7C8D-1111-4222-8333-944455566677" })
        #expect(ready.device.state == "usable" && ready.device.isAvailable && !ready.isUnusable)
        #expect(ready.device.name == "iOS 17.2 (21C62)")
        #expect(ready.device.runtime == ready.device.id)
        #expect(ready.sizeBytes == 7_489_234_123 && ready.rawState == "Ready")

        let broken = try #require(rows.first { $0.device.id == "9E8D7C6B-2222-4333-8444-A55566677788" })
        #expect(broken.device == SimulatorDevice(id: "9E8D7C6B-2222-4333-8444-A55566677788", name: "watchOS 9.4 (20R362)",
                                                 runtime: "9E8D7C6B-2222-4333-8444-A55566677788", state: "unusable",
                                                 isAvailable: false))
        #expect(broken.isUnusable && broken.deletable)

        let locked = try #require(rows.first { $0.device.id == "00000000-AAAA-4BBB-8CCC-DDDDDDDDDDDD" })
        #expect(locked.isUnusable && !locked.deletable && locked.device.name == "xrOS 2.0")
        #expect(try ToolOutputParser.simctlRuntimes(Data("{\n\n}".utf8)).isEmpty)
    }

    // MARK: launchctl / tmutil / brew / docker

    static let launchctlPrint = """
    gui/501/com.example.updater = {
    \tactive count = 0
    \targuments = {
    \t\tpath = /nested/should/not/match
    \t\t--update
    \t}

    \tpath = /Users/me/Library/LaunchAgents/com.example.updater.plist
    \ttype = LaunchAgent
    \tstate = not running

    \tprogram = /Applications/Example.app/Contents/MacOS/Updater
    \tinherited environment = {
    \t\tSSH_AUTH_SOCK => /var/run/com.apple.launchd.abc/Listeners
    \t}

    \tdomain = gui/501 [100023]
    \tproperties = inferred program | managed LWCR | has LWCR
    }
    """

    @Test func parsesLaunchctlPrintPath() {
        #expect(ToolOutputParser.launchdPlistPath(fromPrint: Self.launchctlPrint)
            == "/Users/me/Library/LaunchAgents/com.example.updater.plist")
        let noPath = "gui/501/com.example.submitted = {\n\tactive count = 1\n\targuments = {\n\t\tpath = /x\n\t}\n}\n"
        #expect(ToolOutputParser.launchdPlistPath(fromPrint: noPath) == nil)
        #expect(ToolOutputParser.launchdPlistPath(fromPrint: "Bad request.\nCould not find service \"x\" in domain for user gui: 501\n") == nil)
    }

    @Test func parsesLocalSnapshots() {
        let text = """
        Snapshots for disk /:
        com.apple.TimeMachine.2026-10-20-093015.local
        com.apple.os.update-0123456789ABCDEF0123456789ABCDEF
        com.apple.TimeMachine.2026-10-21-101500.local
        com.apple.TimeMachine.2026-10-21-101500.local
        """
        #expect(ToolOutputParser.localSnapshotDates(text) == ["2026-10-20-093015", "2026-10-21-101500"])
        #expect(ToolOutputParser.localSnapshotDates("Snapshot dates for disk /:\n2026-10-22-080000\n") == ["2026-10-22-080000"])
        #expect(ToolOutputParser.localSnapshotDates("Snapshots for disk /:\n").isEmpty)
        #expect(ToolOutputParser.isSnapshotDate("2026-10-22-080000"))
        #expect(!ToolOutputParser.isSnapshotDate("2026-10-22"))
        #expect(!ToolOutputParser.isSnapshotDate("2026/10/22-080000"))
    }

    @Test func parsesBrewCleanupDryRun() {
        let text = """
        Warning: Skipping aom: most recent version 3.15.2 not installed
        ==> Would autoremove 1 unneeded formula:
        poselib
        Would remove: /Users/me/Library/Logs/Homebrew/glib (64B)
        Would remove: /opt/homebrew/lib/python3.14/site-packages/__pycache__/socks.cpython-314.pyc (35.1KB)
        Would remove: /opt/homebrew/Library/Homebrew/vendor/portable-ruby/3.4.5 (1,579 files, 35.4MB)
        ==> This operation would free approximately 279.9MB of disk space.
        """
        let parsed = ToolOutputParser.brewCleanupDryRun(text)
        #expect(parsed.items == ["autoremove formula poselib",
                                 "/Users/me/Library/Logs/Homebrew/glib (64B)",
                                 "/opt/homebrew/lib/python3.14/site-packages/__pycache__/socks.cpython-314.pyc (35.1KB)",
                                 "/opt/homebrew/Library/Homebrew/vendor/portable-ruby/3.4.5 (1,579 files, 35.4MB)"])
        #expect(parsed.bytes == 293_496_422)   // 279.9 * 1024^2
        #expect(ToolOutputParser.parseSize("64B") == 64)
        #expect(ToolOutputParser.parseSize("1,024KB") == 1_048_576)
        #expect(ToolOutputParser.parseSize("2GB") == 2_147_483_648)
        #expect(ToolOutputParser.parseSize("lots") == nil)
    }

    @Test func parsesDockerDiskUsage() {
        let text = """
        {"Active":"2","Reclaimable":"1.2GB (50%)","Size":"2.4GB","TotalCount":"5","Type":"Images"}
        {"Active":"1","Reclaimable":"5MB (50%)","Size":"10MB","TotalCount":"3","Type":"Containers"}
        {"Active":"1","Reclaimable":"50MB (50%)","Size":"100MB","TotalCount":"2","Type":"Local Volumes"}
        {"Active":"0","Reclaimable":"300MB","Size":"300MB","TotalCount":"10","Type":"Build Cache"}
        """
        #expect(ToolOutputParser.dockerDiskUsage(text) == ["Images: 1.2GB (50%) reclaimable",
                                                         "Containers: 5MB (50%) reclaimable",
                                                         "Build Cache: 300MB reclaimable"])
    }

    @Test func stderrTailIsLimitedAndCutOnACharacterBoundary() {
        let long = Data(String(repeating: "é", count: 3000).utf8)   // 6000 bytes, 2 per character
        let tail = ToolOutputParser.tail(long)
        #expect(tail.utf8.count <= ToolRunner.stderrTailLimit)
        #expect(tail.utf8.count >= ToolRunner.stderrTailLimit - 1)
        #expect(tail.allSatisfy { $0 == "é" })
        let composed = ToolOutputParser.composeTail(notes: ["skipped X: changed since review"], stderr: long)
        #expect(composed.hasPrefix("skipped X: changed since review\n"))
        #expect(composed.utf8.count <= ToolRunner.stderrTailLimit)
    }

    // MARK: Test-process guard

    static let destructiveCommands: [ToolCommand] = [
        .simctlDelete(udids: ["0F6D1E4B-5C0B-4E0A-9C55-6E8E6B1A2B3C"]),
        .simctlPreviewsDelete(udids: ["0F6D1E4B-5C0B-4E0A-9C55-6E8E6B1A2B3C"]),
        .simctlRuntimeDelete(identifier: "5B6A7C8D-1111-4222-8333-944455566677", dryRun: false),
        .launchctlBootout(domain: .gui(uid: getuid()), label: "com.example.updater"),
        .launchctlBootstrap(domain: .gui(uid: getuid()), plistPath: "/Users/me/Library/LaunchAgents/com.example.updater.plist"),
        .pkgutilForget(packageID: "com.example.pkg"),
        .tmutilDeleteLocalSnapshot(date: "2026-10-20-093015"),
        .dockerSystemPrune,
        .brewCleanup,
        .flushDNSCache,
        .reindexSpotlight(volumePath: "/"),
    ]

    @Test func refusesEveryDestructiveCommandInATestProcess() async {
        #expect(EngineEnvironment.isRunningTests)
        let runner = ToolRunner()
        for command in Self.destructiveCommands {
            #expect(ToolRunner.isDestructive(command))
            let result = await runner.run(command)
            #expect(result.exitStatus == ToolRunner.Status.refusedInTestProcess, "\(command)")
            #expect(result.stderrTail == "refused in test process", "\(command)")
            #expect(result.command == command)
            #expect(result.durationSeconds < 1)
        }
        #expect(!ToolRunner.isDestructive(.simctlRuntimeDelete(identifier: "x", dryRun: true)))
    }

    @Test func rejectsBulkAndMalformedArgumentsBeforeRunning() async {
        let runner = ToolRunner(allowDestructiveInTests: true)
        let invalid: [ToolCommand] = [
            .simctlDelete(udids: []),
            .simctlDelete(udids: ["unavailable"]),
            .simctlPreviewsDelete(udids: ["all"]),
            .simctlDelete(udids: ["0F6D1E4B-5C0B-4E0A-9C55-6E8E6B1A2B3C", "booted"]),
            .simctlRuntimeDelete(identifier: "all", dryRun: false),
            .simctlRuntimeDelete(identifier: "--unusable", dryRun: false),
            .launchctlBootout(domain: .gui(uid: getuid()), label: "../evil"),
            .launchctlBootout(domain: .gui(uid: getuid()), label: ""),
            .launchctlBootstrap(domain: .gui(uid: getuid()), plistPath: "relative.plist"),
            .tmutilDeleteLocalSnapshot(date: "/"),
            .pkgutilForget(packageID: "--volume"),
        ]
        for command in invalid {
            let result = await runner.run(command)
            #expect(result.exitStatus == ToolRunner.Status.invalidArguments, "\(command)")
            #expect(ToolRunner.invalidArgument(in: command) != nil)
        }
        await #expect(throws: GlintError.self) { _ = try await runner.preview(.simctlDelete(udids: ["all"])) }
    }

    @Test func refusesAdministratorCommandsWithoutAttempting() async {
        let runner = ToolRunner(allowDestructiveInTests: true)
        let admin: [ToolCommand] = [
            .pkgutilForget(packageID: "com.example.pkg"),
            .reindexSpotlight(volumePath: "/"),
            .launchctlBootout(domain: .system, label: "com.example.daemon"),
            .launchctlBootout(domain: .gui(uid: getuid() + 1), label: "com.example.agent"),
            .launchctlBootstrap(domain: .system, plistPath: "/Library/LaunchDaemons/com.example.daemon.plist"),
        ]
        for command in admin {
            let result = await runner.run(command)
            #expect(result.exitStatus == ToolRunner.Status.needsAdministrator, "\(command)")
            #expect(result.stderrTail == "needs administrator")
            #expect(result.durationSeconds < 1)
        }
    }

    /// Items that do not exist are dropped by the re-list (read-only), so nothing destructive is ever started.
    @Test func runDropsItemsThatAreNoLongerListed() async {
        let runner = ToolRunner(allowDestructiveInTests: true)
        let snapshot = await runner.run(.tmutilDeleteLocalSnapshot(date: "1999-01-01-000000"))
        #expect(snapshot.exitStatus == ToolRunner.Status.changedSinceReview
            || snapshot.stderrTail.contains("re-list before delete failed"))
        let job = await runner.run(.launchctlBootout(domain: .gui(uid: getuid()),
                                                     label: "com.jaewoolee.glint.tests.\(UUID().uuidString.lowercased())"))
        #expect(job.exitStatus == ToolRunner.Status.changedSinceReview)
        #expect(job.stderrTail.contains("is not loaded"))
        let gone = "/private/var/empty/glint-\(UUID().uuidString).plist"
        let bootstrap = await runner.run(.launchctlBootstrap(domain: .gui(uid: getuid()), plistPath: gone))
        #expect(bootstrap.exitStatus == ToolRunner.Status.changedSinceReview)
    }

    @Test(.enabled(if: ToolRunnerTests.hasXcrun))
    func runDropsSimulatorsThatAreNoLongerListed() async {
        let runner = ToolRunner(allowDestructiveInTests: true)
        let devices = await runner.run(.simctlDelete(udids: [UUID().uuidString]))
        #expect(devices.exitStatus == ToolRunner.Status.changedSinceReview)
        #expect(devices.stderrTail.contains("no longer listed"))
        let runtime = await runner.run(.simctlRuntimeDelete(identifier: UUID().uuidString, dryRun: false))
        #expect(runtime.exitStatus == ToolRunner.Status.changedSinceReview)
    }

    // MARK: Live, read-only

    @Test(.enabled(if: ToolRunnerTests.hasXcrun))
    func liveSimctlListingsReturn() async throws {
        let runner = ToolRunner()
        let unavailable = try await runner.list(.unavailableSimulators)
        #expect(unavailable.allSatisfy { !$0.isAvailable && UUID(uuidString: $0.id) != nil })
        _ = try await runner.list(.previewSimulators)
        let runtimes = try await runner.list(.unusableRuntimes)
        #expect(runtimes.allSatisfy { $0.state == "unusable" })
        let preview = try await runner.preview(.simctlDelete(udids: [UUID().uuidString]))
        #expect(preview.affectedItems.isEmpty)
    }

    @Test(.enabled(if: ToolRunnerTests.hasXcrun))
    func dryRunIsNotRefusedInATestProcess() async {
        let result = await ToolRunner().run(.simctlRuntimeDelete(identifier: UUID().uuidString, dryRun: true))
        #expect(result.exitStatus != ToolRunner.Status.refusedInTestProcess)
        #expect(ToolRunner.runtimeDryRunArguments("X") == ["simctl", "runtime", "delete", "--dry-run", "X"])
    }

    @Test func liveLaunchdLookupOfAMissingJobIsNil() async {
        let label = "com.jaewoolee.glint.tests.\(UUID().uuidString.lowercased())"
        #expect(await ToolRunner().launchdJobPlistPath(domain: .gui(uid: getuid()), label: label) == nil)
        #expect(await ToolRunner().launchdJobPlistPath(domain: .gui(uid: getuid()), label: "bad/label") == nil)
    }

    // MARK: ProcessRunner

    @Test func processRunnerDrainsLargeOutputOnBothPipes() async {
        // 1 MB on stdout (far above the 64 KB pipe buffer) and dd's statistics on stderr.
        let out = await ProcessRunner.run("/bin/dd", ["if=/dev/zero", "bs=1000", "count=1000"], timeout: .seconds(30))
        #expect(out.succeeded)
        #expect(out.stdout.count == 1_000_000)
        #expect(out.stderrText.contains("1000000 bytes"))
    }

    @Test func processRunnerTimesOut() async {
        let out = await ProcessRunner.run("/bin/sleep", ["30"], timeout: .milliseconds(300))
        #expect(out.timedOut)
        #expect(!out.succeeded)
        #expect(out.duration < .seconds(10))
    }

    @Test func processRunnerReportsAMissingExecutable() async {
        let out = await ProcessRunner.run("/nonexistent/tool", [], timeout: .seconds(5))
        #expect(out.status == ToolRunner.Status.notInstalled)
        #expect(out.launchFailure != nil)
        let relative = await ProcessRunner.run("ls", [], timeout: .seconds(5))
        #expect(relative.status == ToolRunner.Status.notInstalled)
    }
}

/// A device is junk only when its runtime is gone for good, not merely unavailable to the selected Xcode.
@Suite struct RuntimePresenceTests {
    static let runtimesJSON = """
    {
      "runtimes" : [
        {
          "identifier" : "com.apple.CoreSimulator.SimRuntime.iOS-17-2",
          "isAvailable" : false,
          "availabilityError" : "runtime profile not found using \\"System\\" match policy",
          "name" : "iOS 17.2"
        },
        { "identifier" : "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "isAvailable" : true, "name" : "iOS 26.0" }
      ]
    }
    """

    @Test func unavailableDevicesWhoseRuntimeStillExistsAreNotOrphaned() throws {
        let known = try ToolOutputParser.simctlRuntimeIdentifiers(Data(Self.runtimesJSON.utf8))
        #expect(known == ["com.apple.CoreSimulator.SimRuntime.iOS-17-2", "com.apple.CoreSimulator.SimRuntime.iOS-26-0"])
        let devices = try ToolOutputParser.simctlDevices(Data(ToolRunnerTests.devicesJSON.utf8)).map(\.device)
        #expect(ToolRunner.orphanedDevices(devices, knownRuntimes: known).isEmpty)   // iOS 17.2 is listed, just unavailable
        let orphaned = ToolRunner.orphanedDevices(devices, knownRuntimes: ["com.apple.CoreSimulator.SimRuntime.iOS-26-0"])
        #expect(orphaned.map(\.id) == ["0F6D1E4B-5C0B-4E0A-9C55-6E8E6B1A2B3C"])
        #expect(ToolRunner.orphanedDevices(devices, knownRuntimes: []).count == 1)    // available devices never qualify
        #expect(throws: GlintError.self) { try ToolOutputParser.simctlRuntimeIdentifiers(Data("{}".utf8)) }
    }
}
