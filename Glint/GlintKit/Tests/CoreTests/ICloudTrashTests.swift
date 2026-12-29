import Darwin
import Foundation
import GlintCore
import Testing

/// The iCloud trash category and the one narrow exception it carves out of "~/Library/Mobile Documents is view-only".
@Suite struct ICloudTrashTests {
    static var definition: JunkCategoryDefinition {
        GlintJunkCatalog.catalog.first { $0.id == GlintJunkCatalog.icloudTrashID }!
    }

    struct Harness {
        let fx: Fixture
        let policy: SafetyPolicy
        init() throws {
            fx = try Fixture()
            policy = SafetyPolicy(environment: fx.environment(),
                                  catalog: RootCatalog(junkRoots: GlintJunkCatalog.catalog.rootCatalog))
        }
        var mobile: String { fx.canonicalRoot + "/home/Library/Mobile Documents" }

        func root(_ specIndex: Int) throws -> AllowedRoot {
            try policy.makeRoot(.junk(category: GlintJunkCatalog.icloudTrashID, specIndex: specIndex)).get()
        }

        func admit(_ path: String, root: AllowedRoot, origin: CandidateOrigin = .junk(category: GlintJunkCatalog.icloudTrashID))
            -> Result<Candidate, Refusal> {
            policy.admit(URL(filePath: path), root: root, origin: origin, disposal: .removePermanently, ignore: .empty())
        }

        func scan() async -> JunkCategoryResult? {
            let scanner = JunkScanner(catalog: [ICloudTrashTests.definition], policy: policy)
            let request = JunkScanRequest(categories: [GlintJunkCatalog.icloudTrashID], ignore: .empty(),
                                          fullDiskAccess: .granted, includeTrashInRecommended: true)
            for await event in scanner.scan(request) {
                if case .categoryFinished(let r) = event { return r }
            }
            return nil
        }
    }

    @Test func catalogEntryIsHighRiskPermanentNeverSelectedAndOffByDefault() {
        let def = Self.definition
        #expect(def.group == GlintJunkCatalog.Group.trash)
        #expect(def.risk == .high)
        #expect(def.disposal == .removePermanently)
        #expect(def.smartSelect == [.never])
        #expect(!def.enabledByDefault)
        #expect(def.requiresFullDiskAccess)
        #expect(def.roots.count == 3)
    }

    @Test func scanOffersDirectChildrenOfTheThreeTrashesAndSelectsNothing() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Mobile Documents/com~apple~CloudDocs/.Trash/Report.pages", bytes: 8192)
        try h.fx.file("home/Library/Mobile Documents/.Trash/Old.txt", bytes: 4096)
        try h.fx.file("home/Library/Mobile Documents/iCloud~com~example~Notes/Documents/.Trash/Note.md", bytes: 4096)
        try h.fx.file("home/Library/Mobile Documents/com~apple~CloudDocs/Keep.txt", bytes: 4096)
        try h.fx.file("home/Library/Mobile Documents/iCloud~com~example~Notes/Documents/Live.md", bytes: 4096)

        let result = try #require(await h.scan())

        #expect(Set(result.items.map(\.displayName)) == ["Report.pages", "Old.txt", "Note.md"])
        #expect(result.items.allSatisfy { !$0.isSmartSelected && $0.uncheckedReason == .highRisk })
        #expect(result.items.allSatisfy { $0.candidate.mustRemovePermanently })
        #expect(result.smartSelectedBytes == 0)
    }

    @Test func otherMobileDocumentsPathsStayRefused() throws {
        let h = try Harness()
        try h.fx.file("home/Library/Mobile Documents/com~apple~CloudDocs/Keep.txt")
        try h.fx.file("home/Library/Mobile Documents/.Trash/Folder/Inner.txt")
        try h.fx.file("home/Library/Mobile Documents/iCloud~com~example~Notes/Documents/Live.md")
        try h.fx.file("home/Library/Mobile Documents/com~apple~CloudDocs/Documents/.Trash/Fake.txt")
        let globRoot = try h.root(2)

        #expect(throws: Refusal.cloudSynced) { try h.admit(h.mobile + "/com~apple~CloudDocs", root: globRoot).get() }
        #expect(throws: Refusal.cloudSynced) {
            try h.admit(h.mobile + "/iCloud~com~example~Notes/Documents/Live.md", root: globRoot).get()
        }
        #expect(throws: Refusal.cloudSynced) {   // iCloud Drive's own Documents folder is not an app container
            try h.admit(h.mobile + "/com~apple~CloudDocs/Documents/.Trash/Fake.txt", root: globRoot).get()
        }
        let trashRoot = try h.root(1)
        #expect(throws: Refusal.cloudSynced) { try h.admit(h.mobile + "/.Trash/Folder/Inner.txt", root: trashRoot).get() }
    }

    @Test func otherModulesStayViewOnlyInsideTheTrash() throws {
        let h = try Harness()
        try h.fx.file("home/Library/Mobile Documents/.Trash/Old.txt")
        let trashRoot = try h.root(1)
        let home = try h.policy.makeRoot(.diskMapHome).get()
        let path = h.mobile + "/.Trash/Old.txt"

        #expect(throws: Refusal.cloudSynced) { try h.admit(path, root: trashRoot, origin: .clutter(kind: "large")).get() }
        #expect(throws: Refusal.cloudSynced) { try h.admit(path, root: trashRoot, origin: .junk(category: "userTrash")).get() }
        #expect(throws: Refusal.cloudSynced) { try h.admit(path, root: home, origin: .diskMap).get() }
        #expect(throws: Refusal.cloudSynced) {
            try h.admit(path, root: home, origin: .junk(category: GlintJunkCatalog.icloudTrashID)).get()
        }
    }

    @Test func symlinksAreRefusedAsItemsAndAsTrashRoots() throws {
        let h = try Harness()
        try h.fx.file("home/Documents/Real.txt")
        try h.fx.dir("home/Library/Mobile Documents/com~apple~CloudDocs/.Trash")
        try h.fx.symlink("home/Library/Mobile Documents/com~apple~CloudDocs/.Trash/Alias", to: "../../../../Documents/Real.txt")
        try h.fx.dir("home/Elsewhere")
        try h.fx.symlink("home/Library/Mobile Documents/.Trash", to: "../../Elsewhere")

        let cloudDocs = try h.root(0)
        #expect(throws: Refusal.symlinkInPath) {
            try h.admit(h.mobile + "/com~apple~CloudDocs/.Trash/Alias", root: cloudDocs).get()
        }
        #expect(h.policy.makeRoot(.junk(category: GlintJunkCatalog.icloudTrashID, specIndex: 1)).isFailure)
    }

    @Test func theTrashDirectoriesThemselvesAreNeverCandidates() throws {
        let h = try Harness()
        try h.fx.file("home/Library/Mobile Documents/.Trash/Old.txt")
        try h.fx.file("home/Library/Mobile Documents/iCloud~com~example~Notes/Documents/.Trash/Note.md")
        let globRoot = try h.root(2)

        #expect(throws: Refusal.cloudSynced) { try h.admit(h.mobile + "/.Trash", root: globRoot).get() }
        #expect(throws: Refusal.cloudSynced) {
            try h.admit(h.mobile + "/iCloud~com~example~Notes/Documents/.Trash", root: globRoot).get()
        }
    }

    @Test func anAdmittedTrashChildIsRemovedForGoodEvenWithAlwaysTrash() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Mobile Documents/.Trash/Old.txt")
        var candidate = try h.admit(h.mobile + "/.Trash/Old.txt", root: try h.root(1)).get()
        candidate.mustRemovePermanently = true   // the scanner marks every trash-group item
        let engine = DisposalEngine(policy: h.policy, ignoreStore: InMemoryIgnoreStore(),
                                    log: JSONLDeletionLog(directory: h.fx.root.appending(path: "logs")))

        let plan = await engine.plan([candidate], module: .cleanup, settings: DisposalSettings(alwaysTrash: true))
        var outcomes: [DisposalOutcome] = []
        for await event in engine.execute(plan) { if case .item(let r) = event { outcomes.append(r.outcome) } }

        #expect(plan.items.map(\.method) == [.removePermanently])
        #expect(outcomes == [.removed])
        #expect(!h.fx.exists("home/Library/Mobile Documents/.Trash/Old.txt"))
    }

    @Test func onlyAnICloudTrashCandidateMayBeCloudOnly() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Mobile Documents/.Trash/Old.txt")
        var candidate = try h.admit(h.mobile + "/.Trash/Old.txt", root: try h.root(1)).get()
        candidate.cloud = .dataless

        var other = candidate
        other.origin = .junk(category: "userTrash")
        let engine = DisposalEngine(policy: h.policy, ignoreStore: InMemoryIgnoreStore(),
                                    log: JSONLDeletionLog(directory: h.fx.root.appending(path: "logs")))
        let plan = await engine.plan([candidate, other], module: .cleanup, settings: DisposalSettings(alwaysTrash: false))

        #expect(ICloudTrashRule.permitsCloudOnly(candidate, home: h.policy.environment.homePath))
        #expect(!ICloudTrashRule.permitsCloudOnly(other, home: h.policy.environment.homePath))
        #expect(plan.items.map(\.candidate.origin) == [.junk(category: GlintJunkCatalog.icloudTrashID)])
        #expect(plan.refused.map(\.refusal) == [.notDownloaded])
    }

    @Test func trashChildRuleMatchesOnlyDirectChildrenOfTheThreeTrashes() {
        let home = "/Users/u"
        let m = home + "/Library/Mobile Documents"
        #expect(ICloudTrashRule.isTrashChild(m + "/com~apple~CloudDocs/.Trash/a", home: home))
        #expect(ICloudTrashRule.isTrashChild(m + "/.Trash/a", home: home))
        #expect(ICloudTrashRule.isTrashChild(m + "/iCloud~x~y/Documents/.Trash/a", home: home))
        #expect(ICloudTrashRule.isTrashChild(m.lowercased() + "/.TRASH/a", home: home))   // case-folded volume
        #expect(!ICloudTrashRule.isTrashChild(m + "/.Trash", home: home))
        #expect(!ICloudTrashRule.isTrashChild(m + "/.Trash/a/b", home: home))
        #expect(!ICloudTrashRule.isTrashChild(m + "/com~apple~CloudDocs/Documents/.Trash/a", home: home))
        #expect(!ICloudTrashRule.isTrashChild(m + "/iCloud~x~y/.Trash/a", home: home))
        #expect(!ICloudTrashRule.isTrashChild(home + "/.Trash/a", home: home))
        #expect(!ICloudTrashRule.isTrashChild(m + "/.Trash/Documents/.Trash/x", home: home))   // inside the trash
        #expect(!ICloudTrashRule.isTrashChild(m + "/.hidden/Documents/.Trash/x", home: home))   // no dot containers
        #expect(!ICloudTrashRule.isTrashChild(home + "/Library/CloudStorage/GoogleDrive-x/.Trash/a", home: home))
    }

    @Test func aTrashedFolderHoldingItsOwnTrashIsOfferedOnceAsTheFolder() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Mobile Documents/.Trash/Documents/.Trash/X.txt", bytes: 4096)

        let result = try #require(await h.scan())

        #expect(result.items.map(\.displayName) == ["Documents"])
    }

    @Test func theCloudDocsTrashItselfAndCloudStorageAreRefused() throws {
        let h = try Harness()
        try h.fx.file("home/Library/Mobile Documents/com~apple~CloudDocs/.Trash/a.txt")
        try h.fx.file("home/Library/CloudStorage/GoogleDrive-x/.Trash/a.txt")
        let globRoot = try h.root(2)
        let cloudDocs = try h.root(0)

        #expect(throws: Refusal.cloudSynced) { try h.admit(h.mobile + "/com~apple~CloudDocs/.Trash", root: globRoot).get() }
        #expect(h.admit(h.fx.canonicalRoot + "/home/Library/CloudStorage/GoogleDrive-x/.Trash/a.txt", root: cloudDocs).isFailure)
    }
}

extension Result {
    var isSuccess: Bool { if case .success = self { true } else { false } }
}
