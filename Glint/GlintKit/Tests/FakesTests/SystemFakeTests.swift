import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Fake system services")
struct SystemFakeTests {
    @Test func permissionsGranted() async {
        let world = FakeWorld()
        let permissions = FakePermissions(world: world)
        #expect(await permissions.fullDiskAccess() == .granted)
        #expect(await permissions.access(to: Fixture.url("~/.Trash")) == .readable)
        #expect(await permissions.access(to: Fixture.url("~/Library/Nope")) == .absent)
    }

    @Test("workspace actions are recorded in order and open nothing")
    func workspace() async {
        let world = FakeWorld()
        let workspace = FakeWorkspace(world: world)
        let urls = [Fixture.url("~/Downloads/Docker.dmg")]
        #expect(await workspace.openFullDiskAccessSettings())
        await workspace.revealInFinder(urls)
        await workspace.quickLook(urls)
        #expect(await workspace.chooseFolder().map(FakePath.normalized) == Fixture.path("~/Downloads"))
        await workspace.relaunch()
        #expect(await workspace.openLoginItemsSettings())
        #expect(world.calls == [.openFullDiskAccessSettings, .revealInFinder(urls), .quickLook(urls), .chooseFolder,
                                .relaunch, .openLoginItemsSettings])
    }

    @Test("opening the notification settings is recorded and succeeds")
    func notificationSettingsAreRecorded() async {
        // Arrange
        let world = FakeWorld()
        let workspace = FakeWorkspace(world: world)

        // Act
        let opened = await workspace.openNotificationSettings()

        // Assert
        #expect(opened)
        #expect(world.calls == [.openNotificationSettings])
    }

    @Test("a refusing workspace fails to open the notification settings but still records the call")
    func notificationSettingsRefused() async {
        // Arrange
        let world = FakeWorld(failures: .workspaceRefuses)
        let workspace = FakeWorkspace(world: world)

        // Act
        let opened = await workspace.openNotificationSettings()

        // Assert
        #expect(!opened)
        #expect(world.calls == [.openNotificationSettings])
    }

    @Test("volumes: three targets, start-up disk first, per-volume policies, usage from the tree")
    func volumes() async throws {
        let world = FakeWorld()
        let volumes = FakeVolumes(world: world)
        let targets = await volumes.scanTargets()
        #expect(targets.map(\.name) == ["Macintosh HD", "Time Machine", "백업 SSD"])
        #expect(targets[0].root == .startupDisk && targets[0].isRootFileSystem && targets[0].deletion == .allowed)
        #expect(targets[1].deletion == .viewOnly(.timeMachine))
        #expect(targets[2].deletion == .trashOnly && targets[2].identity?.ignoresOwnership == true)
        for target in targets {
            let usage = try #require(target.usage)
            #expect(usage.used + usage.purgeable + usage.free == usage.total, "\(target.name)")
            #expect(usage.available > 0)
        }
        let startup = try #require(targets[0].usage)
        #expect(startup.purgeable == 12_870_000_000)
        #expect(try await volumes.usage(for: Fixture.url("~/Downloads")) == startup)
        await #expect(throws: GlintError.volumeUnavailable(name: "Nope")) {
            _ = try await volumes.usage(for: URL(filePath: "/Volumes/Nope"))
        }
    }

    @Test("plugging and ejecting a drive reaches every open monitor")
    func volumeMonitor() async throws {
        let world = FakeWorld()
        let volumes = FakeVolumes(world: world)
        let first = volumes.changes(), second = volumes.changes()
        let tm = URL(filePath: "/Volumes/Time Machine", directoryHint: .isDirectory)
        world.simulateVolumeChange(.unmounted(tm))
        #expect(await volumes.scanTargets().count == 2)
        world.simulateVolumeChange(.mounted(tm))
        #expect(try await take(2, from: first) == [.unmounted(tm), .mounted(tm)])
        #expect(try await take(2, from: second) == [.unmounted(tm), .mounted(tm)])
        #expect(await volumes.scanTargets().count == 3)
    }

    @Test("running apps: the live matching rules over the world's apps")
    func runningApps() async {
        let world = FakeWorld()
        let apps = FakeRunningApps(world: world)
        #expect(await apps.runningOwner(matching: JunkScanner.ownerHint(forName: "com.google.Chrome")) == "Google Chrome")
        #expect(await apps.runningOwner(matching: JunkScanner.ownerHint(forName: "Google")) == "Google Chrome")
        #expect(await apps.runningOwner(matching: OwnerHint(appNames: ["카카오톡"])) == "카카오톡")
        #expect(await apps.runningOwner(matching: JunkScanner.ownerHint(forName: "JetBrains")) == nil)
        #expect(await apps.runningOwner(matching: JunkScanner.ownerHint(forName: "com.jaewoolee.Glint")) == nil)
        world.quit(bundleID: "com.google.chrome")
        #expect(await apps.runningOwner(matching: JunkScanner.ownerHint(forName: "com.google.Chrome")) == nil)
        world.launch(SampleRunningApp(bundleID: "com.jetbrains.intellij", name: "IntelliJ IDEA", executableName: "idea"))
        #expect(await apps.runningOwner(matching: OwnerHint(bundleIDs: ["com.jetbrains.intellij"])) == "IntelliJ IDEA")
    }

    @Test("tools: listings, previews and runs change the world")
    func tools() async throws {
        let world = FakeWorld()
        let tools = FakeToolRunner(world: world)
        let unavailable = try await tools.list(.unavailableSimulators)
        #expect(unavailable.map(\.name) == ["iPhone 15", "iPad Air 11-inch (M2)"])
        #expect(unavailable.allSatisfy { !$0.isAvailable })
        let command = ToolCommand.simctlDelete(udids: unavailable.map(\.id))
        let preview = try await tools.preview(command)
        #expect(preview.affectedItems == ["iPhone 15", "iPad Air 11-inch (M2)"] && preview.estimatedBytes == 6_400_000_000)
        #expect(await tools.run(command).exitStatus == 0)
        #expect(try await tools.list(.unavailableSimulators).isEmpty)
        #expect(world.calls == [.toolRun(command)])

        let agent = Fixture.path("~/Library/LaunchAgents/com.google.keystone.agent.plist")
        let gui = LaunchdDomain.gui(uid: 501)
        #expect(await tools.launchdJobPlistPath(domain: gui, label: "com.google.keystone.agent") == agent)
        #expect(await tools.run(.launchctlBootout(domain: gui, label: "com.google.keystone.agent")).exitStatus == 0)
        #expect(await tools.launchdJobPlistPath(domain: gui, label: "com.google.keystone.agent") == nil)
        #expect(await tools.run(.launchctlBootstrap(domain: gui, plistPath: agent)).exitStatus == 0)
        #expect(await tools.launchdJobPlistPath(domain: gui, label: "com.google.keystone.agent") == agent)
        #expect(await tools.run(.launchctlBootout(domain: .system, label: "com.docker.vmnetd")).exitStatus == 1)
        #expect(await tools.run(.pkgutilForget(packageID: "com.docker.pkg")).exitStatus == 1)

        let brewBefore = try #require(Fixture.item(Fixture.junk(world, categories: ["devHomebrew"]), "devHomebrew", "Homebrew"))
        #expect(await tools.run(.brewCleanup).exitStatus == 0)
        let brewAfter = try #require(Fixture.item(Fixture.junk(world, categories: ["devHomebrew"]), "devHomebrew", "Homebrew"))
        #expect(brewBefore.allocatedBytes - brewAfter.allocatedBytes == 2_050_000_000 + 1_260_000_000)
        #expect(try await tools.list(.localSnapshots).count == 2)
    }

    @Test("ignore list: load, add with dedupe, remove, remove by module, missing targets")
    func ignoreStore() async throws {
        let world = FakeWorld()
        let store = FakeIgnoreStore(world: world)
        let loaded = try await store.load()
        #expect(loaded.rules == Fixture.sample.ignoreRules && loaded.loadedAt == world.now)
        #expect(loaded.isIgnored(path: Fixture.path("~/Library/Caches/com.figma.Desktop")))
        #expect(loaded.isIgnored(bundleID: "COM.SPOTIFY.CLIENT"))
        #expect(await store.missingTargets() == [Fixture.sample.ignoreRules[2].id])

        let rule = IgnoreRule(addedFrom: .cleanup, target: .path(Fixture.path("~/Library/Logs/zoom.us")))
        try await store.add([rule, IgnoreRule(addedFrom: .cleanup, target: rule.target)])
        #expect(world.ignoreRules.count == 5)
        try await store.add([IgnoreRule(addedFrom: .spaceMap, target: .bundleID("com.spotify.client"))])
        #expect(world.ignoreRules.count == 5)
        try await store.remove(ids: [rule.id])
        #expect(world.ignoreRules.count == 4)
        try await store.removeAll(addedFrom: .spaceMap)
        #expect(world.ignoreRules.map(\.addedFrom) == [.cleanup, .applications])
        #expect(await store.missingTargets().isEmpty)
    }

    @Test("documents: load the initial value, save replaces it")
    func documentStore() async throws {
        let world = FakeWorld()
        let store = FakeDocumentStore(url: Fixture.url("~/x.json"), initial: [1, 2, 3], defaultValue: [], world: world)
        #expect(try await store.load() == [1, 2, 3])
        try await store.save([4])
        #expect(try await store.load() == [4])
        #expect(store.url.lastPathComponent == "x.json")
    }

    @Test("safety: roots, refusals, revalidation and protection")
    func safety() async throws {
        let world = FakeWorld()
        let safety = FakeSafetyPolicy(world: world)
        let home = try safety.makeRoot(.diskMapHome).get()
        #expect(home.canonicalPath == Fixture.sample.home && home.id == "diskMap.home")
        #expect(try await safety.resolveRoot(.clutter(.home)).get().canonicalPath == Fixture.sample.home)
        let mailRoot = try safety.makeRoot(.junk(category: "mailDownloads", specIndex: 0)).get()
        #expect(mailRoot.canonicalPath.hasSuffix("/com.apple.mail/Data/Library/Mail Downloads"))
        #expect(safety.makeRoot(.junk(category: "mailDownloads", specIndex: 1)) == .failure(.vanished))
        let ssdUUID = "8A41D2F3-6B7C-4D8E-9F01-23456789ABCD"
        #expect(safety.makeRoot(.diskMapVolume(volumeUUID: ssdUUID)) == .failure(.vanished))   // not registered yet
        await safety.updateVolumes(await FakeVolumes(world: world).scanTargets())
        #expect(world.registeredVolumes.count == 3)
        #expect(safety.makeRoot(.diskMapVolume(volumeUUID: "3C9E7B21-4A5D-4F6E-8B7C-9D0E1F2A3B4C"))
                == .failure(.viewOnlyVolume))
        let ssd = try safety.makeRoot(.diskMapVolume(volumeUUID: "8A41D2F3-6B7C-4D8E-9F01-23456789ABCD")).get()
        #expect(ssd.canonicalPath == "/Volumes/백업 SSD" && ssd.volume.ignoresOwnership)
        let ssdTrash = try safety.makeRoot(.volumeTrash(volumeUUID: ssdUUID)).get()
        #expect(ssdTrash.canonicalPath == "/Volumes/백업 SSD/.Trashes/501" && ssdTrash.id == "volumeTrash.\(ssdUUID)")
        #expect(safety.makeRoot(.volumeTrash(volumeUUID: "3C9E7B21-4A5D-4F6E-8B7C-9D0E1F2A3B4C"))
                == .failure(.viewOnlyVolume))
        #expect(safety.writableVolumeUUIDs == [ssdUUID])
        #expect(safety.makeRoot(.library(.caches)) != .failure(.vanished))

        func admit(_ p: String) -> Result<Candidate, Refusal> {
            safety.admit(Fixture.url(p), root: home, origin: .diskMap, disposal: .moveToTrash, ignore: world.ignoreMatcher)
        }
        #expect(admit("~/Library/Keychains") == .failure(.denylisted(Fixture.path("~/Library/Keychains"))))
        #expect(admit("~/Library") == .failure(.protectedUserData(Fixture.path("~/Library"))))
        #expect(admit("~/Library/Mobile Documents") == .failure(.cloudSynced))
        #expect(admit("~/Library/Application Support/\(AppPaths.bundleID)") == .failure(.ownData))
        #expect(admit("~/Documents/세금 2025.pdf") == .failure(.cloudSynced))
        #expect(admit("~/Documents/아카이브 2023.zip") == .failure(.notDownloaded))
        #expect(admit("~/Downloads/nothing.txt") == .failure(.vanished))
        #expect(admit("/Applications/Slack.app") == .failure(.notBeneathRoot))
        #expect(admit("~/Developer/client-site") != .failure(.vanished))
        #expect(admit("~/Library/Application Support")
                == .failure(.protectedUserData(Fixture.path("~/Library/Application Support"))))

        let candidate = try admit("~/Downloads/Docker.dmg").get()
        #expect(candidate.allocatedBytes == 1_620_000_000 && candidate.relativeComponents == ["Downloads", "Docker.dmg"])
        #expect(safety.revalidate(candidate, ignore: world.ignoreMatcher) == .success(candidate.fingerprint))
        world.simulateReplace(at: candidate.path)
        #expect(safety.revalidate(candidate, ignore: world.ignoreMatcher) == .failure(.changed("inode")))
        #expect(safety.locationKey(for: Fixture.url("~/Downloads/")) == Fixture.path("~/Downloads"))

        let xcode = try #require(world.item(at: "/Applications/Xcode.app"))
        #expect(safety.protection(ofPath: xcode.path, fingerprint: xcode.fingerprint(fsid: home.volume.fsid), root: home)
                == .rootOwned)
        let system = try #require(world.item(at: "/System"))
        #expect(safety.protection(ofPath: "/System", fingerprint: system.fingerprint(fsid: home.volume.fsid), root: home)
                == .sipRestricted)
    }

    @Test("clutter: large, old and duplicate files from the tree")
    func clutter() async throws {
        let world = FakeWorld()
        let events = try await collect(FakeClutterScanner(world: world).scan(ClutterRequest(ignore: world.ignoreMatcher)))
        guard case .finished(let result) = events.last else { Issue.record("no result"); return }
        let byName = Dictionary(result.files.map { (FakePath.name($0.candidate.path), $0) }) { a, _ in a }
        #expect(byName["사진 백업 2025.zip"]?.kinds == [.large])
        #expect(byName["졸업 영상 2019.mp4"]?.kinds == [.large, .old])
        #expect(byName["VirtualBox-6.1.50.dmg"]?.kinds == [.large, .old])
        #expect(byName["Docker.raw"]?.kinds == [.large])
        #expect(byName["Install macOS Tahoe.app"] == nil)   // packages are never entered
        let meeting = try #require(result.duplicateGroups.first { $0.bytesEach == 4_820_000_000 })
        #expect(meeting.files == [Fixture.path("~/Downloads/회의 녹화 2026-09-14.mov"),
                                  Fixture.path("~/Movies/회의 녹화 2026-09-14 복사본.mov")])
        #expect(meeting.digest.count == 64 && meeting.reclaimableBytes == 4_820_000_000)
        #expect(result.duplicateGroups.contains { $0.bytesEach == 1_200_000 && $0.files.count == 2 })
        #expect(result.refused.contains { $0.path.hasSuffix("Glint 디자인 시안.fig") && $0.refusal == .cloudSynced })
        #expect(result.files.allSatisfy { $0.candidate.origin != .diskMap && $0.candidate.preferredDisposal == .moveToTrash })
        #expect(result.files.map(\.candidate.allocatedBytes) == result.files.map(\.candidate.allocatedBytes).sorted(by: >))
        let progress = events.compactMap { if case .progress(let p) = $0 { p } else { nil } }
        #expect(progress.last?.phase == .done)
    }
}
