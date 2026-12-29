import Foundation
import GlintCore
@testable import GlintFakes
import Testing

/// GlintKit's own sources, read (never written) to check declarations against the fakes.
enum CoreSources {
    /// <GlintKit>/Tests/FakesTests/<this file> → <GlintKit>/<folder>.
    static func directory(_ folder: String) -> URL {
        var url = URL(filePath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }
        return url.appending(path: folder, directoryHint: .isDirectory).standardizedFileURL
    }

    /// The `.swift` files directly inside `folder`, sorted by name.
    static func swiftFiles(in folder: String) throws -> [(name: String, text: String)] {
        let urls = try FileManager.default.contentsOfDirectory(at: directory(folder), includingPropertiesForKeys: nil)
        return try urls.filter { $0.pathExtension == "swift" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    /// Every `public protocol` declared at column 0 in the files of `folders`.
    static func publicProtocols(in folders: [String]) throws -> Set<String> {
        var names = Set<String>()
        for folder in folders {
            for (_, text) in try swiftFiles(in: folder) {
                for line in text.components(separatedBy: "\n") where line.hasPrefix("public protocol ") {
                    names.insert(String(line.dropFirst("public protocol ".count).prefix { $0.isLetter || $0.isNumber }))
                }
            }
        }
        return names
    }
}

@Suite("Services inventory")
struct ServicesInventoryTests {
    /// One fake per GlintCore protocol: how to build it, and the conformance it must have. Adding a protocol to
    /// Core/Model (or Core/Engine) without a fake here fails `everyProtocolHasAFake`.
    static let fakes: [String: (make: @Sendable (FakeWorld) async throws -> Any, conforms: @Sendable (Any) -> Bool)] = [
        "SecurityChecking": ({ _ in FakeSecurity() }, { $0 is any SecurityChecking }),
        "CleanupAdvising": ({ _ in FakeAdvisor() }, { $0 is any CleanupAdvising }),
        "AssistantKeyStoring": ({ _ in FakeAssistantKeys() }, { $0 is any AssistantKeyStoring }),
        "PermissionChecking": ({ FakePermissions(world: $0) }, { $0 is any PermissionChecking }),
        "WorkspaceActions": ({ FakeWorkspace(world: $0) }, { $0 is any WorkspaceActions }),
        "VolumeProviding": ({ FakeVolumes(world: $0) }, { $0 is any VolumeProviding }),
        "JunkScanning": ({ FakeJunkScanner(world: $0) }, { $0 is any JunkScanning }),
        "ElectronAppFinding": ({ FakeElectronApps(world: $0) }, { $0 is any ElectronAppFinding }),
        "DiskScanning": ({ FakeDiskScanner(world: $0) }, { $0 is any DiskScanning }),
        "MapBrowsing": ({ world in
            FakeDiskScanner(world: world).makeSession(Fixture.tree(world), scanRoot: try Fixture.homeRoot(world),
                                                      ignore: world.ignoreMatcher)
        }, { $0 is any MapBrowsing }),
        "BubbleLayoutComputing": ({ _ in CirclePacker() }, { $0 is any BubbleLayoutComputing }),
        "Disposing": ({ FakeDisposal(world: $0) }, { $0 is any Disposing }),
        "DeletionLogging": ({ FakeDeletionLog(world: $0) }, { $0 is any DeletionLogging }),
        "IgnoreListStoring": ({ FakeIgnoreStore(world: $0) }, { $0 is any IgnoreListStoring }),
        "RunningAppsProviding": ({ FakeRunningApps(world: $0) }, { $0 is any RunningAppsProviding }),
        "ToolRunning": ({ FakeToolRunner(world: $0) }, { $0 is any ToolRunning }),
        "DocumentStoring": ({ FakeDocumentStore(url: Fixture.url("~/doc.json"), initial: [ModuleScanSummary](),
                                                defaultValue: [], world: $0) }, { $0 is any DocumentStoring }),
        "SafetyChecking": ({ FakeSafetyPolicy(world: $0) }, { $0 is any SafetyChecking }),
        "RootResolving": ({ FakeSafetyPolicy(world: $0) }, { $0 is any RootResolving }),
        "ItemSizing": ({ FakeItemSizer(world: $0) }, { $0 is any ItemSizing }),
        "ReclaimEstimating": ({ FakeReclaimEstimator(world: $0) }, { $0 is any ReclaimEstimating }),
        "ClutterScanning": ({ FakeClutterScanner(world: $0) }, { $0 is any ClutterScanning }),
        "AppCataloging": ({ FakeAppCatalog(world: $0) }, { $0 is any AppCataloging }),
        "ResourceFinding": ({ FakeResourceFinder(world: $0) }, { $0 is any ResourceFinding }),
        "InstallerFinding": ({ FakeInstallerFinder(world: $0) }, { $0 is any InstallerFinding }),
        "AppsScanning": ({ FakeAppsScanner(world: $0) }, { $0 is any AppsScanning }),
        "Uninstalling": ({ FakeUninstaller(world: $0) }, { $0 is any Uninstalling }),
        "AppProcessControlling": ({ FakeAppProcessControl(world: $0) }, { $0 is any AppProcessControlling }),
        "PrivilegedRemoving": ({ FakePrivilegedRemover(world: $0) }, { $0 is any PrivilegedRemoving }),
        "MaintenanceScanning": ({ FakeMaintenance(world: $0) }, { $0 is any MaintenanceScanning }),
        "LoginItemsManaging": ({ FakeLoginItems(world: $0) }, { $0 is any LoginItemsManaging }),
        "ClassicLoginItemAccess": ({ FakeClassicLoginItems(world: $0) }, { $0 is any ClassicLoginItemAccess }),
        "SystemVitalsProviding": ({ FakeSystemVitals(world: $0) }, { $0 is any SystemVitalsProviding }),
        "TrashSizing": ({ FakeTrashSizer(world: $0) }, { $0 is any TrashSizing }),
        "UserNoticePosting": ({ FakeUserNotices(world: $0) }, { $0 is any UserNoticePosting }),
        "ProcessMonitoring": ({ FakeProcessMonitor(world: $0) }, { $0 is any ProcessMonitoring }),
        "PrivilegedRunning": ({ FakePrivileged(world: $0) }, { $0 is any PrivilegedRunning }),
        "PurgeableRecovering": ({ FakePurgeableRecovery(world: $0) }, { $0 is any PurgeableRecovering }),
        "ConnectedDevicesProviding": ({ FakeConnectedDevices(world: $0) }, { $0 is any ConnectedDevicesProviding }),
        "SelfRemoving": ({ FakeSelfRemover(world: $0) }, { $0 is any SelfRemoving }),
        "ImageThumbnailing": ({ FakeImageThumbnails(world: $0) }, { $0 is any ImageThumbnailing }),
    ]

    static func isFakeType(_ value: Any) -> Bool {
        let name = String(reflecting: type(of: value))
        return name.hasPrefix("GlintFakes.Fake") || name == "GlintCore.CirclePacker"
    }

    /// Applications-module protocols whose fakes land with that module (research/cmm5 synthesis first).
    static let pendingFakes: Set<String> = []

    @Test func everyProtocolHasAFake() async throws {
        let declared = try CoreSources.publicProtocols(in: ["Core/Model", "Core/Engine"]).subtracting(Self.pendingFakes)
        #expect(declared.isSuperset(of: ["PermissionChecking", "Disposing", "RunningAppsProviding", "DocumentStoring"]))
        #expect(declared.subtracting(Self.fakes.keys).isEmpty, "no fake for \(declared.subtracting(Self.fakes.keys))")
        #expect(Set(Self.fakes.keys).subtracting(declared).isEmpty,
                "fakes listed for protocols Core no longer declares: \(Set(Self.fakes.keys).subtracting(declared))")
        let world = FakeWorld()
        for (name, fake) in Self.fakes.sorted(by: { $0.key < $1.key }) {
            let value = try await fake.make(world)
            #expect(fake.conforms(value), "\(type(of: value)) does not conform to \(name)")
            #expect(Self.isFakeType(value), "\(name) is served by \(type(of: value)), not a GlintFakes type")
        }
    }

    @Test("Services.fake fills every member with a fake")
    func everyMemberIsFake() throws {
        let services = Services.fake()
        let members = Array(Mirror(reflecting: services).children)
        #expect(members.count == 34)
        for member in members {
            let label = try #require(member.label)
            #expect(Self.isFakeType(member.value), "\(label) is \(type(of: member.value))")
            let protocols = Self.fakes.filter { $0.key != "SafetyChecking" && $0.value.conforms(member.value) }.map(\.key)
            #expect(!protocols.isEmpty, "\(label) conforms to no listed protocol")
        }
        #expect(services.bubbles is CirclePacker)
        #expect(services.rootResolver is FakeSafetyPolicy)
        #expect(services.clutter is FakeClutterScanner)
    }

    @Test("MapBrowsing comes from DiskScanning.makeSession")
    func sessionComesFromTheScanner() async throws {
        let world = FakeWorld()
        let services = Services.fake(world: world)
        let tree = Fixture.tree(world)
        let root = try await services.rootResolver.resolveRoot(.diskMapHome).get()
        let session = services.disk.makeSession(tree, scanRoot: root, ignore: world.ignoreMatcher)
        #expect(session is FakeMapSession)
        #expect(await session.rootNode().id == tree.root)
    }

    @Test("every fake source file opens with one header comment")
    func fakeFilesHaveAHeader() throws {
        for (name, text) in try CoreSources.swiftFiles(in: "Fakes") {
            #expect(text.hasPrefix("// GlintFakes"), "\(name) has no header comment")
            #expect(text.contains("Public API:"), "\(name) header does not list its public API")
        }
    }

    @Test("no fake reaches the file system, a process or the network")
    func fakesStayInMemory() throws {
        let forbidden = ["FileManager", "Process(", "URLSession", "open(", "lstat(", "stat(", "unlink", "rename(",
                         "Data(contentsOf", "contentsOfFile", "NSWorkspace", "posix_spawn", "UTType"]
        for (name, text) in try CoreSources.swiftFiles(in: "Fakes") {
            let code = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            for token in forbidden {
                #expect(!code.contains(token), "\(name) uses \(token)")
            }
        }
    }
}
