import Foundation
@testable import GlintCore
import Testing

@Suite struct AppCatalogTests {
    private func makeApp(_ fx: Fixture, at relative: String, id: String, name: String? = nil, version: String = "1.0",
                         helpers: [String] = []) throws {
        var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "Main",
                                   "CFBundleName": (relative as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")]
        if let name { info["CFBundleDisplayName"] = name }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try fx.dir(relative + "/Contents/MacOS")
        try data.write(to: fx.root.appending(path: relative + "/Contents/Info.plist"))
        try fx.file(relative + "/Contents/MacOS/Main", bytes: 8192)
        for h in helpers {
            let hinfo = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": h], format: .xml, options: 0)
            try fx.dir(relative + "/Contents/Library/LoginItems/\(h).app/Contents")
            try hinfo.write(to: fx.root.appending(path: relative + "/Contents/Library/LoginItems/\(h).app/Contents/Info.plist"))
        }
    }

    @Test func listsAppsAcrossFoldersAndEnrichesThem() async throws {
        let fx = try Fixture()
        try makeApp(fx, at: "Applications/Alpha.app", id: "com.example.Alpha", name: "Alpha App", helpers: ["com.example.alpha.helper"])
        try makeApp(fx, at: "Applications/Utilities/Beta.app", id: "com.example.beta")
        try makeApp(fx, at: "Applications/Gamma.app", id: "com.vendor.Gamma")
        try fx.dir("Applications/Setapp")
        try makeApp(fx, at: "Applications/Setapp/Delta.app", id: "com.setapp.delta")
        try fx.file("Applications/notes.txt", bytes: 10)
        try fx.dir("Applications/Alpha.app/Contents/Resources")               // nested package content is never an app
        try makeApp(fx, at: "Applications/Alpha.app/Contents/Resources/Inner.app", id: "com.example.inner")
        try fx.symlink("Applications/Alias.app", to: "Gamma.app")                  // folded into Gamma
        try makeApp(fx, at: "Other/Hidden.app", id: "com.other.hidden")             // only reachable via the link
        try fx.symlink("Applications/Linked.app", to: "../Other/Hidden.app")

        let service = AppCatalogService(environment: fx.environment(), folders: [
            .init(url: fx.root.appending(path: "Applications"), depth: 2),
            .init(url: fx.root.appending(path: "Applications/Setapp"), depth: 1, source: .setapp),
        ])
        var listed: [InstalledApp] = []
        var updated: [InstalledApp] = []
        var finished: Int?
        for await event in service.scan() {
            switch event {
            case .listed(let apps): listed = apps
            case .updated(let app): updated.append(app)
            case .finished(let n): finished = n
            case .failed(let e): Issue.record("failed \(e)")
            }
        }
        #expect(finished == listed.count)
        #expect(Set(listed.map(\.name)) == ["Alpha App", "Beta", "Gamma", "Delta", "Hidden"])
        #expect(listed.filter { $0.name == "Gamma" }.count == 1)
        #expect(listed.first { $0.name == "Gamma" }?.url.lastPathComponent == "Gamma.app")   // the real entry wins
        #expect(listed.first { $0.name == "Alpha App" }?.bundleID == "com.example.alpha")   // normalised
        #expect(listed.first { $0.name == "Delta" }?.source == .setapp)
        #expect(listed.first { $0.name == "Gamma" }?.source == .direct)
        #expect(listed.allSatisfy { $0.removability == .removable && $0.bundleBytesIsProvisional })
        let linked = try #require(listed.first { $0.name == "Hidden" })
        #expect(linked.url.lastPathComponent == "Linked.app" && linked.resolvedURL.lastPathComponent == "Hidden.app")
        // Setapp folder apps appear once even though /Applications depth-2 listing also reaches them.
        #expect(listed.filter { $0.name == "Delta" }.count == 1)

        #expect(updated.count == listed.count)
        let alpha = try #require(updated.first { $0.name == "Alpha App" })
        #expect(alpha.embeddedBundleIDs == ["com.example.alpha.helper"])
        #expect(alpha.bundleBytes ?? 0 >= 8192 && alpha.bundleBytesIsProvisional == false)
        #expect(alpha.signing == nil)        // unsigned fixture bundle
        #expect(alpha.vendor == "example")
        #expect(alpha.version == "1.0" && alpha.executableName == "Main")
        #expect(await service.app(forBundleID: "COM.EXAMPLE.ALPHA")?.name == "Alpha App")
    }

    @Test func realSafariIsASystemAppWithSigning() async throws {
        // Read-only look at a real Apple app on this Mac (nothing is sized or modified).
        let url = URL(filePath: "/Applications/Safari.app")
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
        let basic = try #require(AppCatalogService.basicInfo(url: url, forcedSource: nil))
        let signing = try #require(AppCatalogService.signingInfo(bundleURL: basic.resolvedURL))
        #expect(signing.satisfiesAnchorApple)
        #expect(basic.removability == .system)       // SF_RESTRICTED + root-owned, even without a platform identifier
        #expect(basic.bundleID == "com.apple.safari")
        #expect(AppCatalogService.vendorName(fromCertificateSummary: "Developer ID Application: Google LLC (EQHXZ8M8AV)") == "Google LLC")
        #expect(AppCatalogService.vendorName(fromBundleID: "com.google.chrome") == "google")
    }
}
