// swift-tools-version: 6.2
// GlintKit: everything except the thin app shell (research/DECISIONS.md D3).
//
//   GlintCore      Model (domain types + service protocols), engines (scan, dispose, safety), Logging, Platform.
//                  Nonisolated by default.
//   GlintFakes     deterministic fakes of every service protocol over one in-memory world; the default everywhere,
//                  so a view that forgets the injection can never delete anything.
//   GlintFeatures  SwiftUI views, stores, the glass design system. MainActor by default.
import PackageDescription

/// Swift 6 language mode is complete strict concurrency already; these are the "approachable concurrency"
/// upcoming features fixed for every target, plus the zero-warnings rule enforced by the compiler.
let concurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .treatAllWarnings(as: .error),
]

/// Default isolation for UI code: MainActor (same as the Xcode app template).
let mainActorByDefault: [SwiftSetting] = concurrency + [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "GlintKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "GlintFeatures", targets: ["GlintFeatures"]),
        .library(name: "GlintCore", targets: ["GlintCore"]),
        .library(name: "GlintFakes", targets: ["GlintFakes"]),
        // The privileged helper's contract: linked by the app (through GlintCore) and by the daemon alone.
        .library(name: "GlintHelperKit", targets: ["GlintHelperKit"]),
        // Developer smoke tool: read-only scans of the real Mac from the terminal (never disposes anything).
        .executable(name: "glint-dev", targets: ["GlintDev"]),
    ],
    targets: [
        .target(name: "GlintHelperKit", path: "HelperKit", swiftSettings: concurrency),
        .target(name: "GlintCore", dependencies: ["GlintHelperKit", "GlintAutomationCore"], path: "Core", swiftSettings: concurrency),
        .target(name: "GlintFakes", dependencies: ["GlintCore"], path: "Fakes", swiftSettings: concurrency),
        .target(name: "GlintAutomationCore", path: "AutomationCore", swiftSettings: [.treatAllWarnings(as: .error)]),
        .target(name: "GlintAutomation", dependencies: ["GlintAutomationCore", "GlintCore"],
                path: "Automation", swiftSettings: [.treatAllWarnings(as: .error)]),
        .testTarget(name: "GlintAutomationCoreTests", dependencies: ["GlintAutomationCore"],
                    path: "Tests/AutomationCoreTests", swiftSettings: [.treatAllWarnings(as: .error)]),
        .testTarget(name: "GlintAutomationTests", dependencies: ["GlintAutomation", "GlintAutomationCore", "GlintCore"],
                    path: "Tests/AutomationTests", swiftSettings: [.treatAllWarnings(as: .error)]),
        .target(name: "GlintFeatures", dependencies: ["GlintCore", "GlintFakes", "GlintAutomation"], path: "Features",
                swiftSettings: mainActorByDefault),
        .executableTarget(name: "GlintDev", dependencies: ["GlintCore"], path: "Dev", swiftSettings: concurrency),
        .testTarget(name: "GlintCoreTests", dependencies: ["GlintCore"], path: "Tests/CoreTests",
                    swiftSettings: concurrency),
        .testTarget(name: "GlintFakesTests", dependencies: ["GlintFakes", "GlintCore"], path: "Tests/FakesTests",
                    swiftSettings: concurrency),
        .testTarget(name: "GlintFeatureTests", dependencies: ["GlintFeatures", "GlintCore", "GlintFakes"],
                    path: "Tests/FeatureTests", swiftSettings: mainActorByDefault),
    ],
    swiftLanguageModes: [.v6]
)
