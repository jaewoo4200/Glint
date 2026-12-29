import Foundation
import GlintCore
import Testing

@Suite struct CatalogTests {
    @Test func idsAreUniqueAndRootsResolve() {
        let ids = GlintJunkCatalog.catalog.map(\.id)
        #expect(Set(ids).count == ids.count)
        for def in GlintJunkCatalog.catalog {
            #expect(!def.roots.isEmpty, "\(def.id) has roots")
            for spec in def.roots {
                switch spec {
                case .children(let p, _), .item(let p, _): #expect(p.hasPrefix("~/") || p.hasPrefix("/"), "\(def.id): \(p)")
                case .glob(let p, _): #expect(p.contains("*") && spec.rootPath?.contains("*") == false, "\(def.id): \(p)")
                case .mountedVolumeTrashes, .tool, .electronCaches: break
                }
            }
        }
    }

    /// PureMac regression: no path is owned by two categories. An `.item` path that is a direct child of another
    /// category's `.children` root must be hidden there.
    @Test func noPathIsOwnedTwice() {
        let catalog = GlintJunkCatalog.catalog
        var owners: [String: [String]] = [:]
        for def in catalog {
            for spec in def.roots {
                switch spec {
                case .item(let p, _): owners[p, default: []].append(def.id)
                case .children(let root, _):
                    // every other category's .item directly under this root must be hidden here
                    for other in catalog where other.id != def.id {
                        for s in other.roots {
                            if case .item(let p, _) = s, (p as NSString).deletingLastPathComponent == root {
                                let leaf = (p as NSString).lastPathComponent
                                #expect(def.hidden.matches(leaf), "\(def.id) must hide \(leaf) (owned by \(other.id))")
                            }
                        }
                    }
                default: break
                }
            }
        }
        for (path, ids) in owners { #expect(ids.count == 1, "\(path) owned by \(ids)") }
    }

    /// Every category root is accepted by the safety policy and a child beneath it is admitted (the engine can act
    /// on what the catalog describes). Runs in a fixture home that mirrors the catalog's paths.
    @Test func everyRootIsUsableByTheEngine() throws {
        let fx = try Fixture()
        let env = fx.environment()
        var catalogRoots: [String: [String]] = [:]
        for def in GlintJunkCatalog.catalog {
            catalogRoots[def.id] = def.roots.map { $0.rootPath ?? "" }
            for spec in def.roots {
                guard let rootPath = spec.rootPath else { continue }
                let expanded = env.expand(rootPath)
                guard expanded.hasPrefix(env.homePath) else { continue }   // absolute system roots: v2
                let itemName: String
                switch spec {
                case .item(let p, _): itemName = (p as NSString).lastPathComponent
                default: itemName = "sample-item"
                }
                try FileManager.default.createDirectory(atPath: expanded + "/" + itemName, withIntermediateDirectories: true)
                try Data(repeating: 1, count: 4096).write(to: URL(filePath: expanded + "/" + itemName + "/f.bin"))
            }
        }
        let policy = SafetyPolicy(environment: env, catalog: RootCatalog(junkRoots: catalogRoots))
        for def in GlintJunkCatalog.catalog {
            for (index, spec) in def.roots.enumerated() {
                guard let rootPath = spec.rootPath, env.expand(rootPath).hasPrefix(env.homePath) else { continue }
                switch policy.makeRoot(.junk(category: def.id, specIndex: index)) {
                case .failure(let r): Issue.record("\(def.id)[\(index)] root refused: \(r)")
                case .success(let root):
                    let itemName: String
                    switch spec {
                    case .item(let p, _): itemName = (p as NSString).lastPathComponent
                    case .glob: continue
                    default: itemName = "sample-item"
                    }
                    let url = URL(filePath: root.canonicalPath).appending(path: itemName)
                    if case .failure(let r) = policy.admit(url, root: root, origin: .junk(category: def.id),
                                                           disposal: def.disposal, ignore: .empty()) {
                        Issue.record("\(def.id)[\(index)] child refused: \(r)")
                    }
                }
            }
        }
    }

    @Test func fullScanOnFixtureFindsEveryCategory() async throws {
        let fx = try Fixture()
        let env = fx.environment()
        for def in GlintJunkCatalog.catalog {
            for spec in def.roots {
                guard let rootPath = spec.rootPath, env.expand(rootPath).hasPrefix(env.homePath) else { continue }
                let name: String = if case .item(let p, _) = spec { (p as NSString).lastPathComponent } else { "x" }
                var dir = env.expand(rootPath) + "/" + name
                if case .glob(let pattern, _) = spec {
                    dir = env.expand(pattern).replacingOccurrences(of: "*", with: "g")
                }
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try Data(repeating: 1, count: 8192).write(to: URL(filePath: dir + "/f.bin"))
            }
        }
        let policy = SafetyPolicy(environment: env, catalog: RootCatalog(junkRoots: GlintJunkCatalog.catalog.rootCatalog))
        // Tool-backed categories: simctl "reports" the fixture child "x" as an unavailable simulator.
        let scanner = JunkScanner(catalog: GlintJunkCatalog.catalog, policy: policy, tools: FixtureTools())
        var results: [JunkCategoryResult] = []
        for await event in scanner.scan(JunkScanRequest(categories: GlintJunkCatalog.catalog.map(\.id), ignore: .empty(), fullDiskAccess: .unknown)) {
            if case .categoryFinished(let r) = event { results.append(r) }
        }
        // Only categories with a root under the fixture home can find the planted children (absolute system roots: v2).
        let homeBacked = Set(GlintJunkCatalog.catalog.filter { def in
            def.roots.contains { spec in spec.rootPath.map { env.expand($0).hasPrefix(env.homePath) } ?? false }
        }.map(\.id))
        for r in results where r.id != "volumeTrash" && homeBacked.contains(r.id) {
            #expect(!r.items.isEmpty, "\(r.id) found nothing")
        }
        #expect(results.first { $0.id == "xcodeSimulators" }?.items.first?.candidate.preferredDisposal == .tool(.simctlDelete(udids: ["x"])))
        #expect(results.first { $0.id == "xcodeArchives" }?.items.first?.isSmartSelected == false)
        #expect(results.first { $0.id == "devHomebrew" }?.items.first?.isSmartSelected == true)
        #expect(results.first { $0.id == "userTrash" }?.items.first?.isSmartSelected == false)   // opt-in only
        #expect(results.first { $0.id == "iosBackups" }?.items.first?.uncheckedReason == .highRisk)
    }
}

/// simctl for the fixture: the planted child "x" is an unavailable simulator; nothing else is listed.
private final class FixtureTools: ToolRunning, Sendable {
    func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview { ToolPreview(command: command, affectedItems: []) }
    func run(_ command: ToolCommand) async -> ToolResult { ToolResult(command: command, exitStatus: 0, stderrTail: "", durationSeconds: 0) }
    func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] {
        listing == .unavailableSimulators ? [SimulatorDevice(id: "x", name: "iPhone x", runtime: "iOS 17.5", state: "Shutdown", isAvailable: false)] : []
    }
    func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? { nil }
    func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState { LaunchdDomainState() }
}
