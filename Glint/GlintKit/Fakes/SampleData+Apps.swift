// GlintFakes · SampleData+Apps: the sample Mac's installed apps, the files that make leftovers, the launchd plists
// the library index parses and the package receipts. Resources are NOT listed here: the fakes classify the sample
// tree with the live rules (ResourceClassifier), so the fake and the real engine agree on what belongs to an app.
//
// Public API:
//   SampleData.apps / launchdPlists / receipts / launchServicesKnownIDs / catalogLastSeen   (stored on SampleData)
import Foundation
import GlintCore

extension SampleData {
    static func signing(team: String?, summary: String?, platform: Int? = nil, apple: Bool = false,
                        adHoc: Bool = false, groups: [String] = []) -> CodeSigningInfo {
        CodeSigningInfo(teamID: team, leafCertificateSummary: summary, platformIdentifier: platform,
                        satisfiesAnchorApple: apple, isAdHoc: adHoc, appGroups: groups)
    }

    /// Items the Applications module needs on top of the standard tree: a system app, a vendor-folder child, an
    /// orphaned editor, a VPN that left its agent behind, a retired group container, a privileged helper.
    static func appWorldItems(home: String, uid: UInt32, reference: Date) -> [SampleItem] {
        func days(_ d: Double) -> Date { reference.addingTimeInterval(-d * 86_400) }
        func dir(_ path: String, _ bytes: ByteCount, files: Int, days d: Double, owner: UInt32? = nil) -> SampleItem {
            let p = path.hasPrefix("~") ? home + path.dropFirst(1) : path
            return SampleItem(path: p, kind: .directory, bytes: bytes, files: files, modified: days(d),
                              ownerUID: owner ?? (p.hasPrefix(home + "/") ? uid : 0))
        }
        func file(_ path: String, _ bytes: ByteCount, days d: Double, owner: UInt32? = nil) -> SampleItem {
            let p = path.hasPrefix("~") ? home + path.dropFirst(1) : path
            return SampleItem(path: p, kind: .file, bytes: bytes, files: 1, modified: days(d),
                              ownerUID: owner ?? (p.hasPrefix(home + "/") ? uid : 0))
        }
        func pkg(_ path: String, _ bytes: ByteCount, files: Int, days d: Double, owner: UInt32? = nil) -> SampleItem {
            let p = path.hasPrefix("~") ? home + path.dropFirst(1) : path
            return SampleItem(path: p, kind: .package, bytes: bytes, files: files, modified: days(d),
                              ownerUID: owner ?? (p.hasPrefix(home + "/") ? uid : 0))
        }
        return [
            pkg("/System/Applications/Calculator.app", 9_800_000, files: 210, days: 400),
            pkg("/Applications/zoom.us.app", 420_000_000, files: 1_300, days: 14, owner: uid),
            dir("~/Library/Application Support/Google/Chrome/Default", 2_400_000_000, files: 8_600, days: 0.05),
            dir("~/Library/Application Support/com.example.oldeditor", 310_000_000, files: 1_200, days: 400),
            dir("~/Library/Caches/com.example.oldeditor", 96_000_000, files: 640, days: 400),
            file("~/Library/Preferences/com.example.oldeditor.plist", 14_000, days: 400),
            file("~/Library/LaunchAgents/com.sample.vpn.agent.plist", 4_096, days: 300),
            dir("~/Library/HTTPStorages/com.sample.vpn", 8_000_000, files: 12, days: 300),
            dir("~/Library/Saved Application State/com.sample.vpn.savedState", 1_200_000, files: 4, days: 300),
            dir("~/Library/Group Containers/QWERT12345.group.com.example.retired", 140_000_000, files: 900, days: 500),
            file("/Library/PrivilegedHelperTools/com.docker.vmnetd", 1_800_000, days: 80),
        ]
    }

    /// The catalog after the enrichment pass. Unused at 180 days: IntelliJ IDEA (and Spotify, which the ignore
    /// list hides). Root-owned bundles need the privileged route; Calculator is a system app; Glint is itself.
    /// Architectures: universal, Apple silicon only, Intel only (IntelliJ IDEA, Spotify), and unknown (Figma, zoom.us).
    static func standardApps(home: String, uid: UInt32, reference: Date) -> [InstalledApp] {
        func days(_ d: Double) -> Date { reference.addingTimeInterval(-d * 86_400) }
        func app(_ path: String, id: BundleID?, name: String, version: String?, vendor: String?, source: AppSource,
                 removability: Removability, lastUsed: Date?, activity: Date? = nil, added: Date,
                 signing: CodeSigningInfo?, embedded: [BundleID] = [], executable: String? = nil,
                 architecture: AppArchitecture? = nil) -> InstalledApp {
            let url = URL(filePath: path, directoryHint: .isDirectory)
            let owner: UInt32 = removability == .removable || removability == .glintItself ? uid : 0
            return InstalledApp(url: url, resolvedURL: url, bundleID: id?.lowercased(), name: name, version: version,
                                executableName: executable ?? name, vendor: vendor, source: source, signing: signing,
                                embeddedBundleIDs: embedded.map { $0.lowercased() }, ownerUID: owner, removability: removability,
                                lastUsed: lastUsed, lastActivityEstimate: activity, dateAdded: added, bundleBytes: nil,
                                bundleBytesIsProvisional: true, resourceBytes: nil, resourceBytesIsProvisional: true,
                                cacheKey: AppCacheKey(path: path, inode: 0, infoPlistModified: added, bundleVersion: version),
                                architecture: architecture)
        }
        return [
            app("/System/Applications/Calculator.app", id: "com.apple.calculator", name: "계산기", version: "11.0", vendor: "Apple",
                source: .system, removability: .system, lastUsed: days(1), added: days(400),
                signing: signing(team: nil, summary: "Software Signing", platform: 26, apple: true), executable: "Calculator",
                architecture: .universal),
            app("/Applications/Docker.app", id: "com.docker.docker", name: "Docker Desktop", version: "4.45", vendor: "Docker Inc",
                source: .direct, removability: .removable, lastUsed: days(18), added: days(200),
                signing: signing(team: "9BNSXJN65R", summary: "Developer ID Application: Docker Inc (9BNSXJN65R)"),
                embedded: ["com.docker.vmnetd", "com.docker.helper"], executable: "Docker Desktop", architecture: .appleSilicon),
            app("/Applications/Figma.app", id: "com.figma.Desktop", name: "Figma", version: "125.6", vendor: "Figma, Inc.",
                source: .direct, removability: .removable, lastUsed: days(25), added: days(300),
                signing: signing(team: "T8RA8NE3B7", summary: "Developer ID Application: Figma, Inc. (T8RA8NE3B7)")),
            app("/Applications/Glint.app", id: AppPaths.bundleID, name: "Glint", version: "0.1", vendor: "jaewoo",
                source: .direct, removability: .glintItself, lastUsed: reference, added: days(1),
                signing: signing(team: "VJVTG9T37N", summary: "Apple Development: demo@example.com (DEMO123456)"),
                architecture: .appleSilicon),
            app("/Applications/Google Chrome.app", id: "com.google.Chrome", name: "Google Chrome", version: "131.0", vendor: "Google LLC",
                source: .direct, removability: .removable, lastUsed: days(0.05), added: days(500),
                signing: signing(team: "EQHXZ8M8AV", summary: "Developer ID Application: Google LLC (EQHXZ8M8AV)"),
                embedded: ["com.google.chrome.helper", "com.google.chrome.helper.renderer"], architecture: .universal),
            app("/Applications/IntelliJ IDEA.app", id: "com.jetbrains.intellij", name: "IntelliJ IDEA", version: "2024.3", vendor: "JetBrains s.r.o.",
                source: .direct, removability: .removable, lastUsed: days(200), added: days(400),
                signing: signing(team: "2ZEFAR8TH3", summary: "Developer ID Application: JetBrains s.r.o. (2ZEFAR8TH3)"), executable: "idea",
                architecture: .intel),
            app("/Applications/KakaoTalk.app", id: "com.kakao.KakaoTalkMac", name: "카카오톡", version: "3.8", vendor: "Kakao Corp.",
                source: .appStore, removability: .needsAdmin, lastUsed: days(0.3), added: days(600),
                signing: signing(team: "D6M3V6RD4M", summary: "Apple Mac OS Application Signing"), executable: "KakaoTalk",
                architecture: .universal),
            app("/Applications/Slack.app", id: "com.tinyspeck.slackmacgap", name: "Slack", version: "4.46", vendor: "Slack Technologies, Inc.",
                source: .direct, removability: .removable, lastUsed: days(0.2), added: days(400),
                signing: signing(team: "BQR82RBBHL", summary: "Developer ID Application: Slack Technologies, Inc. (BQR82RBBHL)"),
                architecture: .appleSilicon),
            app("/Applications/Spotify.app", id: "com.spotify.client", name: "Spotify", version: "1.2.50", vendor: "Spotify",
                source: .direct, removability: .removable, lastUsed: days(220), added: days(700),
                signing: signing(team: "2FNC3A47ZF", summary: "Developer ID Application: Spotify (2FNC3A47ZF)"), architecture: .intel),
            app("/Applications/Visual Studio Code.app", id: "com.microsoft.VSCode", name: "Visual Studio Code", version: "1.95", vendor: "Microsoft Corporation",
                source: .direct, removability: .removable, lastUsed: days(6), added: days(300),
                signing: signing(team: "UBF8T346G9", summary: "Developer ID Application: Microsoft Corporation (UBF8T346G9)"), executable: "Electron",
                architecture: .universal),
            app("/Applications/Xcode.app", id: "com.apple.dt.Xcode", name: "Xcode", version: "27.1", vendor: "Apple",
                source: .appStore, removability: .needsAdmin, lastUsed: days(1), added: days(21),
                signing: signing(team: nil, summary: "Apple Mac OS Application Signing", apple: true), architecture: .appleSilicon),
            app("/Applications/zoom.us.app", id: "us.zoom.xos", name: "zoom.us", version: "6.2", vendor: "Zoom Video Communications, Inc.",
                source: .direct, removability: .removable, lastUsed: days(14), added: days(250),
                signing: signing(team: "BJ4HAAB9B3", summary: "Developer ID Application: Zoom Video Communications, Inc. (BJ4HAAB9B3)")),
        ]
    }

    /// What LibraryIndexer would parse from the launchd plists in the tree.
    static func standardLaunchdPlists(home: String, uid: UInt32) -> [LaunchdJob] {
        [
            LaunchdJob(plistURL: URL(filePath: home + "/Library/LaunchAgents/com.google.keystone.agent.plist"),
                       label: "com.google.keystone.agent", domain: .gui(uid: uid),
                       program: home + "/Library/Google/GoogleSoftwareUpdate/GoogleSoftwareUpdate.bundle/Contents/MacOS/ksagent",
                       associatedBundleIDs: [], programExists: true, isPlaceholder: false),
            LaunchdJob(plistURL: URL(filePath: home + "/Library/LaunchAgents/com.spotify.webhelper.plist"),
                       label: "com.spotify.webhelper", domain: .gui(uid: uid),
                       program: "/Applications/Spotify.app/Contents/MacOS/SpotifyWebHelper",
                       associatedBundleIDs: [], programExists: true, isPlaceholder: false),
            LaunchdJob(plistURL: URL(filePath: home + "/Library/LaunchAgents/com.sample.vpn.agent.plist"),
                       label: "com.sample.vpn.agent", domain: .gui(uid: uid),
                       program: "/Applications/Sample VPN.app/Contents/MacOS/vpn-agent",
                       associatedBundleIDs: [], programExists: false, isPlaceholder: false),
            LaunchdJob(plistURL: URL(filePath: "/Library/LaunchDaemons/com.docker.vmnetd.plist"),
                       label: "com.docker.vmnetd", domain: .system, program: "/Library/PrivilegedHelperTools/com.docker.vmnetd",
                       associatedBundleIDs: ["com.docker.docker"], programExists: true, isPlaceholder: false),
        ]
    }

    static func standardReceipts(reference: Date) -> PkgReceiptIndex {
        func days(_ d: Double) -> Date { reference.addingTimeInterval(-d * 86_400) }
        return PkgReceiptIndex(receiptsDirModified: days(33), receipts: [
            PkgReceipt(id: "com.docker.vmnetd.pkg", volume: "/", location: "", installDate: days(80),
                       sampleLeafPaths: ["/Library/LaunchDaemons/com.docker.vmnetd.plist", "/Library/PrivilegedHelperTools/com.docker.vmnetd"],
                       isLive: true),
            PkgReceipt(id: "com.example.oldeditor.pkg", volume: "/", location: "Applications", installDate: days(900),
                       sampleLeafPaths: [], isLive: false),
        ])
    }
}
