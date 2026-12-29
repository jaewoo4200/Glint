import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Apps fakes")
struct AppsFakeTests {
    @Test func catalogScanListsThenEnrichesEveryApp() async throws {
        let world = FakeWorld()
        let events = try await collect(FakeAppCatalog(world: world).scan(), "catalog")
        guard case .listed(let listed) = events.first else { Issue.record("no listed event"); return }
        #expect(listed.count == world.sample.apps.count && listed.allSatisfy(\.bundleBytesIsProvisional))
        let updated = events.compactMap { if case .updated(let a) = $0 { a } else { nil } }
        #expect(updated.count == listed.count && updated.allSatisfy { !$0.bundleBytesIsProvisional && $0.bundleBytes != nil })
        let chrome = try #require(updated.first { $0.bundleID == "com.google.chrome" })
        #expect(chrome.bundleBytes == 1_380_000_000 && (chrome.resourceBytes ?? 0) > 0)
        guard case .finished(let count) = events.last else { Issue.record("no finished event"); return }
        #expect(count == listed.count)
        #expect(await FakeAppCatalog(world: world).app(forBundleID: "COM.GOOGLE.CHROME")?.name == "Google Chrome")
    }

    @Test func catalogFailureSwitch() async throws {
        let world = FakeWorld(failures: .appCatalogFails)
        let events = try await collect(FakeAppCatalog(world: world).scan(), "catalog")
        #expect(events.count == 2)
        guard case .failed(let error) = events[1] else { Issue.record("expected failed"); return }
        #expect(error == .permissionDenied(path: "/Applications", posixCode: EIO))
        let overviews = try await collect(FakeAppsScanner(world: world).overview(ignore: .empty(), unusedDays: 180, fullDiskAccess: .granted), "overview")
        #expect(overviews.count == 1 && overviews[0].isComplete)
    }

    @Test func resourcesFollowTheLiveRules() async throws {
        let world = FakeWorld()
        let finder = FakeResourceFinder(world: world)
        let catalog = FakeAppCatalog(world: world).currentApps()
        let index = try await finder.buildIndex()
        let chrome = try #require(catalog.first { $0.bundleID == "com.google.chrome" })
        let resources = await finder.resources(for: chrome, in: index, catalog: catalog, ignore: world.ignoreMatcher)
        let home = world.sample.home
        let byPath = Dictionary(uniqueKeysWithValues: resources.map { ($0.id, $0) })
        #expect(byPath["/Applications/Google Chrome.app"]?.kind == .bundle)
        #expect(byPath[home + "/Library/Application Support/Google/Chrome"]?.evidence.first?.rule == .vendorFolderAppName)
        #expect(byPath[home + "/Library/Caches/Google/Chrome"]?.evidence.first?.rule == .vendorFolderAppName)
        #expect(byPath[home + "/Library/Preferences/com.google.Chrome.plist"]?.evidence.first?.rule == .exactBundleID)
        #expect(byPath[home + "/Library/Saved Application State/com.google.Chrome.savedState"]?.kind == .savedState)
        #expect(byPath[home + "/Library/LaunchAgents/com.google.keystone.agent.plist"]?.evidence.first?.rule == .vendorPrefix)
        #expect(byPath[home + "/Library/Caches/com.google.SoftwareUpdate"]?.evidence.first?.rule == .vendorPrefix)

        let figma = try #require(catalog.first { $0.bundleID == "com.figma.desktop" })
        let figmaResources = await finder.resources(for: figma, in: index, catalog: catalog, ignore: world.ignoreMatcher)
        #expect(figmaResources.map(\.kind) == [.bundle])            // its cache is on the ignore list

        let docker = try #require(catalog.first { $0.bundleID == "com.docker.docker" })
        let dockerResources = await finder.resources(for: docker, in: index, catalog: catalog, ignore: world.ignoreMatcher)
        let daemon = try #require(dockerResources.first { $0.kind == .launchDaemon })
        #expect(daemon.needsAdmin && daemon.evidence.first?.rule == .associatedBundleIdentifiers)
        #expect(dockerResources.contains { $0.kind == .privilegedHelper })
        #expect(dockerResources.contains { $0.kind == .pkgReceipt && $0.evidence.first?.detail == "com.docker.vmnetd.pkg" })
        #expect(dockerResources.contains { $0.kind == .container && $0.evidence.first?.rule == .exactBundleID })
        #expect(dockerResources.contains { $0.id == home + "/Library/Logs/Docker Desktop" })

        var sizes: [LocationKey: ByteCount] = [:]
        for await update in finder.sizes(of: resources) { sizes[update.resourceID] = update.bytes }
        #expect(sizes[home + "/Library/Application Support/Google/Chrome"] == ByteCount(5_000_000_000))
    }

    @Test func leftoversAreTheOrphansOnly() async throws {
        let world = FakeWorld()
        let finder = FakeResourceFinder(world: world)
        let catalog = FakeAppCatalog(world: world).currentApps()
        let groups = await finder.leftovers(in: try await finder.buildIndex(), catalog: catalog, ignore: world.ignoreMatcher)
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        #expect(Set(byID.keys) == ["com.example.oldeditor", "com.example.widget", "com.sample.vpn", "com.example.retired"])
        #expect(byID["com.example.oldeditor"]?.strength == .strong && byID["com.example.oldeditor"]?.totalBytes == 310_000_000 + 96_000_000 + 14_000)
        #expect(byID["com.example.oldeditor"]?.regenerableBytes == 96_000_000)
        #expect(byID["com.sample.vpn"]?.resources.count == 3 && byID["com.sample.vpn"]?.strength == .medium)
        #expect(byID["com.example.retired"]?.strength == .weak)
        #expect(byID["com.example.widget"]?.strength == .weak)   // a preferences file alone is a weak trace
    }

    @Test func installersComeFromDownloadsAndDesktop() async throws {
        let world = FakeWorld()
        let files = await FakeInstallerFinder(world: world).installers(in: InstallerScope.allCases, ignore: world.ignoreMatcher)
        let names = files.map { $0.url.lastPathComponent }
        #expect(names == ["사진 백업 2025.zip", "Docker.dmg", "JetBrains Toolbox-2.6.1.dmg", "googlechrome.dmg",
                          "Slack-4.46.101-macOS.dmg", "KakaoTalk_Mac.dmg", "VirtualBox-6.1.50.dmg", "node-v22.12.0.pkg"])
        #expect(files.allSatisfy { $0.candidate != nil && $0.refusal == nil })
        #expect(files.first { $0.url.lastPathComponent == "Slack-4.46.101-macOS.dmg" }?.matchingAppName == "Slack")
        #expect(files.first { $0.url.lastPathComponent == "Docker.dmg" }?.matchingAppName == nil)   // the app is "Docker Desktop"
    }

    @Test func overviewGrowsInFourSteps() async throws {
        let world = FakeWorld()
        let steps = try await collect(FakeAppsScanner(world: world).overview(ignore: world.ignoreMatcher, unusedDays: 180, fullDiskAccess: .granted), "overview")
        #expect(steps.count == 4 && steps.dropLast().allSatisfy { !$0.isComplete } && steps.last?.isComplete == true)
        #expect(steps[1].unusedAppIDs == ["/Applications/IntelliJ IDEA.app"])      // Spotify is ignored
        #expect(steps[2].leftovers.count == 4 && steps[3].installers.count == 8)
    }

    @Test func uninstallQuitsTrashesAndDropsTheApp() async throws {
        let world = FakeWorld()
        let services = Services.fake(world: world)
        let catalog = FakeAppCatalog(world: world).currentApps()
        let slack = try #require(catalog.first { $0.bundleID == "com.tinyspeck.slackmacgap" })
        let index = try await services.resources.buildIndex()
        let resources = await services.resources.resources(for: slack, in: index, catalog: catalog, ignore: world.ignoreMatcher)
        let plan = await services.uninstaller.makePlan([UninstallSelection(subject: .app(slack), resources: resources)], mode: .uninstall)
        #expect(plan.toQuit.map(\.id) == [slack.id] && plan.privileged.isEmpty && plan.privilegedRoute == nil)
        #expect(plan.userDisposal.items.contains { $0.candidate.id == "/Applications/Slack.app" && $0.method == .moveToTrash })
        #expect(plan.estimatedBytes > 520_000_000)

        let events = try await collect(services.uninstaller.execute(plan), "uninstall")
        let stages = events.compactMap { if case .stage(let s) = $0 { s } else { nil } }
        #expect(stages == [.revalidating, .quitting, .trashing, .rescanning])
        guard case .finished(let report) = events.last else { Issue.record("no report"); return }
        #expect(report.completedApps == [slack.id] && report.skippedApps.isEmpty)
        #expect(report.disposal.results.allSatisfy { $0.outcome == .trashed || $0.outcome == .removed })
        #expect(world.isRemoved("/Applications/Slack.app") && world.item(at: world.sample.home + "/.Trash/Slack.app") != nil)
        #expect(!world.runningApps.contains { $0.bundleID == "com.tinyspeck.slackmacgap" })
        #expect(!FakeAppCatalog(world: world).currentApps().contains { $0.id == slack.id })
        #expect(world.deletionRecords.contains { $0.path == "/Applications/Slack.app" && $0.phase == .result })
    }

    @Test func rootOwnedBundlesGoThroughThePrivilegedRoute() async throws {
        let world = FakeWorld()
        let services = Services.fake(world: world)
        let catalog = FakeAppCatalog(world: world).currentApps()
        let kakao = try #require(catalog.first { $0.bundleID == "com.kakao.kakaotalkmac" })
        let index = try await services.resources.buildIndex()
        let resources = await services.resources.resources(for: kakao, in: index, catalog: catalog, ignore: world.ignoreMatcher)
        let plan = await services.uninstaller.makePlan([UninstallSelection(subject: .app(kakao), resources: resources)], mode: .uninstall)
        #expect(plan.privileged.map(\.kind) == [.appBundle] && plan.privilegedRoute == .finderAppleEvent)
        let events = try await collect(services.uninstaller.execute(plan), "uninstall")
        guard case .finished(let report) = events.last else { Issue.record("no report"); return }
        #expect(report.privilegedResults.first?.outcome == .trashed && report.completedApps == [kakao.id])
        #expect(world.isRemoved("/Applications/KakaoTalk.app"))
        #expect(world.deletionRecords.contains { $0.path == "/Applications/KakaoTalk.app" && $0.phase == .intent })
    }

    @Test func anAppThatWillNotQuitIsSkippedWhole() async throws {
        let world = FakeWorld(failures: .appWillNotQuit)
        let services = Services.fake(world: world)
        let catalog = FakeAppCatalog(world: world).currentApps()
        let slack = try #require(catalog.first { $0.bundleID == "com.tinyspeck.slackmacgap" })
        let index = try await services.resources.buildIndex()
        let resources = await services.resources.resources(for: slack, in: index, catalog: catalog, ignore: world.ignoreMatcher)
        let plan = await services.uninstaller.makePlan([UninstallSelection(subject: .app(slack), resources: resources)], mode: .uninstall)
        let events = try await collect(services.uninstaller.execute(plan), "uninstall")
        let skipped = events.compactMap { if case .appSkipped(let s) = $0 { s } else { nil } }
        #expect(skipped.map(\.reason) == [UninstallToken.quitTimedOut])
        guard case .finished(let report) = events.last else { Issue.record("no report"); return }
        #expect(report.completedApps.isEmpty && report.disposal.results.isEmpty)
        #expect(!world.isRemoved("/Applications/Slack.app"))
    }

    @Test func resetKeepsTheBundleAndLeftoversRemoveTheGroup() async throws {
        let world = FakeWorld()
        let services = Services.fake(world: world)
        let catalog = FakeAppCatalog(world: world).currentApps()
        let chrome = try #require(catalog.first { $0.bundleID == "com.google.chrome" })
        let index = try await services.resources.buildIndex()
        let resources = await services.resources.resources(for: chrome, in: index, catalog: catalog, ignore: world.ignoreMatcher)
        let reset = await services.uninstaller.makePlan([UninstallSelection(subject: .app(chrome), resources: resources)], mode: .reset)
        #expect(!reset.userDisposal.items.contains { $0.candidate.id == "/Applications/Google Chrome.app" })
        #expect(!reset.userDisposal.items.contains { $0.candidate.id.hasSuffix("com.google.keystone.agent.plist") })
        #expect(reset.toQuit.map(\.id) == [chrome.id])

        let groups = await services.resources.leftovers(in: index, catalog: catalog, ignore: world.ignoreMatcher)
        let editor = try #require(groups.first { $0.id == "com.example.oldeditor" })
        let plan = await services.uninstaller.makePlan([UninstallSelection(subject: .leftover(editor), resources: editor.resources)], mode: .leftovers)
        #expect(plan.toQuit.isEmpty && plan.userDisposal.items.count == 3)
        let events = try await collect(services.uninstaller.execute(plan), "leftovers")
        guard case .finished(let report) = events.last else { Issue.record("no report"); return }
        #expect(report.completedApps == ["com.example.oldeditor"])
        #expect(world.isRemoved(world.sample.home + "/Library/Caches/com.example.oldeditor"))
        let after = await services.resources.leftovers(in: try await services.resources.buildIndex(), catalog: catalog, ignore: world.ignoreMatcher)
        #expect(!after.contains { $0.id == "com.example.oldeditor" })
    }

    @Test func processControlFollowsTheWorld() async throws {
        let world = FakeWorld()
        let control = FakeAppProcessControl(world: world)
        let running = await control.runningApps()
        #expect(running.contains { $0.bundleID == "com.google.Chrome" && $0.bundleURL.map(FakePath.normalized) == "/Applications/Google Chrome.app" })
        #expect(await control.quit(bundle: URL(filePath: "/Applications/Figma.app"), timeout: .seconds(1)) == .notRunning)
        #expect(await control.quit(bundle: URL(filePath: "/Applications/Google Chrome.app"), timeout: .seconds(1)) == .quit)
        #expect(!world.runningApps.contains { $0.bundleID == "com.google.Chrome" })
    }
}
