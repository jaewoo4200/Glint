import Foundation
@testable import GlintCore
import Testing

@Suite struct LeftoverFinderTests {
    @Test func orphansAreGroupedGradedAndGuarded() async throws {
        let lib = try LibraryFixture()
        let fx = lib.fx
        // A gone editor: support folder, caches, preferences and a helper child -> one strong group.
        try fx.file("home/Library/Application Support/com.gone.editor/db", bytes: 100)
        try fx.file("home/Library/Caches/com.gone.editor/c", bytes: 100)
        try fx.file("home/Library/Caches/com.gone.editor.helper/c", bytes: 100)
        try fx.file("home/Library/Preferences/com.gone.editor.plist", bytes: 100)
        // A VPN that left its agent (program missing) and HTTP storage -> medium.
        try LibraryFixture.plist(fx, "home/Library/LaunchAgents/com.gone.vpn.agent.plist",
                                 ["Label": "com.gone.vpn.agent", "Program": "/Applications/Gone VPN.app/Contents/MacOS/agent"])
        try fx.file("home/Library/HTTPStorages/com.gone.vpn/s", bytes: 100)
        // A retired group container -> weak.
        try fx.file("home/Library/Group Containers/QWERT12345.group.com.gone.shared/s", bytes: 100)
        // Vendor siblings of an installed app: caches only -> skipped; support folder -> medium.
        try fx.file("home/Library/Caches/com.example.updater/c", bytes: 100)
        try fx.file("home/Library/Application Support/com.example.legacy/d", bytes: 100)
        // Apple's, recently seen, and still-known ids never show.
        try fx.file("home/Library/Preferences/com.apple.screensaver.plist", bytes: 100)
        try fx.file("home/Library/Preferences/com.recent.app.plist", bytes: 100)
        try fx.file("home/Library/Preferences/com.known.app.plist", bytes: 100)
        // Not reverse-DNS or protected: never a candidate.
        try fx.file("home/Library/Caches/Homebrew/x", bytes: 100)
        try fx.file("home/Library/Caches/org.swift.swiftpm/x", bytes: 100)

        let finder = lib.finder(appExists: { $0 == "com.known.app" }, lastSeen: ["com.recent.app": Date().addingTimeInterval(-5 * 86_400)])
        let index = try await finder.buildIndex()
        let groups = await finder.leftovers(in: index, catalog: [lib.alpha, lib.beta], ignore: .empty())
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        #expect(Set(byID.keys) == ["com.gone.editor", "com.gone.vpn", "com.gone.shared", "com.example.legacy"])

        let editor = try #require(byID["com.gone.editor"])
        #expect(editor.strength == .strong && editor.displayName == "editor")
        let editorNames = Set(editor.resources.map { ($0.id as NSString).lastPathComponent })
        #expect(editorNames == ["com.gone.editor", "com.gone.editor.helper", "com.gone.editor.plist"])
        #expect(editor.resources.first { $0.id.hasSuffix("com.gone.editor.helper") }?.evidence.first?.rule == .childOfBundleID)
        #expect(editor.resources.allSatisfy { !$0.isPreselected(mode: .leftovers) || $0.kind.isRegenerable })

        let vpn = try #require(byID["com.gone.vpn"])
        #expect(vpn.strength == .medium && vpn.displayName == "vpn")
        #expect(Set(vpn.resources.map(\.kind)) == [.launchAgent, .httpStorage])

        #expect(byID["com.gone.shared"]?.strength == .weak)
        #expect(byID["com.gone.shared"]?.resources.first?.kind == .groupContainer)
        #expect(byID["com.example.legacy"]?.strength == .medium)
    }

    @Test func sizesRefillTheTotals() throws {
        let group = LeftoverGroup(id: "x", displayName: "x", strength: .weak, resources: [
            AppResource(id: "/a", url: URL(filePath: "/a"), kind: .caches, location: .caches, score: 100, evidence: [], sharedWith: [], needsAdmin: false, tccProtected: false),
            AppResource(id: "/b", url: URL(filePath: "/b"), kind: .container, location: .containers, score: 100, evidence: [], sharedWith: [], needsAdmin: false, tccProtected: false),
        ], totalBytes: 0, regenerableBytes: 0)
        let sized = LeftoverFinder.withSizes(group, sizes: ["/a": 10, "/b": 20])
        #expect(sized.totalBytes == 30 && sized.regenerableBytes == 10)
    }
}
