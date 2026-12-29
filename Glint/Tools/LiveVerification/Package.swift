// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GlintLiveVerification",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../../GlintKit")],
    targets: [
        .executableTarget(name: "glint-live-verify", dependencies: [
            .product(name: "GlintCore", package: "GlintKit"),
            .product(name: "GlintHelperKit", package: "GlintKit")
        ]),
        .executableTarget(name: "GlintUpgradeFixture", dependencies: [
            .product(name: "GlintCore", package: "GlintKit")
        ]),
        .executableTarget(name: "GlintFixtureChild")
    ]
)
