import Foundation
import GlintCore
import Testing

@Suite struct ResourceMatchingTests {
    static func app(_ path: String, id: String?, name: String, vendor: String? = nil, team: String? = nil,
                    groups: [String] = [], embedded: [String] = [], executable: String? = nil) -> InstalledApp {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        return InstalledApp(url: url, resolvedURL: url, bundleID: id?.lowercased(), name: name, version: "1.0",
                            executableName: executable ?? name, vendor: vendor, source: .direct,
                            signing: CodeSigningInfo(teamID: team, leafCertificateSummary: nil, platformIdentifier: nil,
                                                     satisfiesAnchorApple: false, isAdHoc: false, appGroups: groups),
                            embeddedBundleIDs: embedded.map { $0.lowercased() }, ownerUID: 501, removability: .removable,
                            bundleBytesIsProvisional: false, resourceBytesIsProvisional: false,
                            cacheKey: AppCacheKey(path: path, inode: 1))
    }

    @Test func longestIDWinsOnDotBoundaries() {
        let table = ResourceMatching.ClaimTable(catalog: [
            Self.app("/Applications/Alpha.app", id: "com.example.alpha", name: "Alpha", embedded: ["com.example.alpha.helper"]),
            Self.app("/Applications/Beta.app", id: "com.example.alpha.beta", name: "Beta"),
        ])
        #expect(table.claimant(ofName: "com.example.alpha")?.claimant.appID == "/Applications/Alpha.app")
        #expect(table.claimant(ofName: "com.example.alpha")?.exact == true)
        #expect(table.claimant(ofName: "com.example.alpha.cache")?.claimant.appID == "/Applications/Alpha.app")
        #expect(table.claimant(ofName: "com.example.alpha.cache")?.exact == false)
        #expect(table.claimant(ofName: "com.example.alpha.helper")?.claimant.isEmbedded == true)
        #expect(table.claimant(ofName: "com.example.alpha.beta.data")?.claimant.appID == "/Applications/Beta.app")
        #expect(table.claimant(ofName: "com.example.alphabet") == nil)           // no boundary: not Alpha's
        #expect(table.claimant(ofName: "com.example") == nil)
        #expect(table.isPrefixOfAnyID("com.example"))
        #expect(!table.isPrefixOfAnyID("com.exam"))
    }

    @Test func namesAndIDsAreNormalised() {
        #expect(ResourceMatching.normalizedName("com.Example.Alpha.plist") == "com.example.alpha")
        #expect(ResourceMatching.normalizedName("com.example.alpha.savedState") == "com.example.alpha")
        #expect(ResourceMatching.normalizedName("com.example.alpha.binarycookies") == "com.example.alpha")
        #expect(ResourceMatching.normalizedName("Alpha") == "alpha")
        #expect(ResourceMatching.vendorPrefix(of: "com.example.alpha") == "com.example")
        #expect(ResourceMatching.vendorPrefix(of: "alpha.example") == nil)
        #expect(ResourceMatching.vendorPrefix(of: "company.example.alpha") == nil)
        #expect(ResourceMatching.isReverseDNS("com.example.alpha"))
        #expect(ResourceMatching.isReverseDNS("homebrew.mxcl.redis"))
        #expect(!ResourceMatching.isReverseDNS("homebrew.mxcl"))             // two tokens: a file name as often as an id
        #expect(!ResourceMatching.isReverseDNS("default.store"))
        #expect(!ResourceMatching.isReverseDNS("skct_6.3-updater"))
        #expect(!ResourceMatching.isReverseDNS("f450f245265502c7.litertlm"))
        #expect(!ResourceMatching.isReverseDNS("zoom.us"))
        #expect(!ResourceMatching.isReverseDNS("Google Chrome"))
        #expect(!ResourceMatching.isReverseDNS("com..example"))
        #expect(ResourceMatching.sharedPrefix("com.amplitude.storage.a", "com.amplitude.storage.b") == "com.amplitude.storage")
        #expect(ResourceMatching.sharedPrefix("com.google.a", "com.google.b") == nil)
        #expect(ResourceMatching.isProtectedNamespace("com.apple.finder"))
        #expect(ResourceMatching.isProtectedNamespace("ABCDE12345.group.com.apple.notes"))
        #expect(!ResourceMatching.isProtectedNamespace("com.applesoft.x"))
    }

    @Test func groupContainerNamesAndDisplayNames() {
        #expect(ResourceMatching.teamStripped("ABCDE12345.group.com.example.shared") == "group.com.example.shared")
        #expect(ResourceMatching.teamPrefix("ABCDE12345.group.com.example.shared") == "ABCDE12345")
        #expect(ResourceMatching.teamStripped("group.com.example.shared") == nil)
        #expect(ResourceMatching.teamStripped("abcde12345.x") == nil)
        #expect(ResourceMatching.displayName(forOrphanID: "com.openai.atlas", originalName: "com.openai.Atlas.plist") == "Atlas")
        #expect(ResourceMatching.displayName(forOrphanID: "com.example.studio.helper", originalName: nil) == "studio")
        #expect(ResourceMatching.displayName(forOrphanID: "group.com.example.retired", originalName: nil) == "retired")
        #expect(ResourceMatching.displayName(forOrphanID: "helper", originalName: nil) == "helper")
    }

    @Test func crashReportProcessNames() {
        #expect(ResourceMatching.crashReportProcessName("Slack-2026-10-12-091233.ips") == "slack")
        #expect(ResourceMatching.crashReportProcessName("Code Helper_2024-01-01-120000.crash") == "code helper")
        #expect(ResourceMatching.crashReportProcessName("Xcode-2026-09-30-174501_Jaewoos-Mac.ips") == "xcode")
        #expect(ResourceMatching.crashReportProcessName("notes.txt") == nil)
    }

    @Test func displayNamesOfAnApp() {
        let names = ResourceMatching.displayNames(of: Self.app("/Applications/Visual Studio Code.app", id: "com.microsoft.vscode",
                                                          name: "Visual Studio Code", executable: "Electron"))
        #expect(names == ["visual studio code", "electron"])
        let short = ResourceMatching.displayNames(of: Self.app("/Applications/Go.app", id: "x.y.go", name: "Go"))
        #expect(short.isEmpty)   // two letters are never a name match
    }
}
