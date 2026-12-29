import AppKit
import Foundation
import GlintCore
#if DEBUG
import GlintFakes
#endif

/// What happens once at launch, before any window: process I/O policies, the service set, the stores.
public enum AppLaunch {
    public enum Mode: Equatable { case live, fake }

    #if DEBUG
    /// `-GlintFakeData YES` (Xcode scheme toggle) or a test process selects the fakes; everything else is live.
    public static func mode(arguments: [String] = CommandLine.arguments, isTestProcess: Bool = EngineEnvironment.isRunningTests) -> Mode {
        if isTestProcess { return .fake }
        if let i = arguments.firstIndex(of: "-GlintFakeData"), i + 1 < arguments.count, arguments[i + 1].lowercased() == "yes" {
            return .fake
        }
        return .live
    }

    /// `-GlintModule cleanup` opens on that module (screen captures, demos); nil otherwise.
    public static func launchModule(arguments: [String] = CommandLine.arguments) -> Module? {
        guard let i = arguments.firstIndex(of: "-GlintModule"), i + 1 < arguments.count else { return nil }
        return Module(stored: arguments[i + 1])
    }

    /// `-GlintFakeFailures partialDisposalFailure,fullDiskAccessDenied` turns fake failure switches on so error states
    /// can be captured. Names are FakeFailures' static members; unknown names are ignored.
    public static func fakeFailures(arguments: [String] = CommandLine.arguments) -> FakeFailures {
        guard let i = arguments.firstIndex(of: "-GlintFakeFailures"), i + 1 < arguments.count else { return [] }
        let byName: [String: FakeFailures] = [
            "fullDiskAccessDenied": .fullDiskAccessDenied, "junkRootsUnreadable": .junkRootsUnreadable,
            "diskScanFails": .diskScanFails, "volumeDisappears": .volumeDisappears,
            "partialDisposalFailure": .partialDisposalFailure, "ignoreListUnavailable": .ignoreListUnavailable,
            "deletionLogFails": .deletionLogFails, "toolFails": .toolFails, "corruptDocuments": .corruptDocuments,
            "documentsUnreadable": .documentsUnreadable, "workspaceRefuses": .workspaceRefuses,
            "appCatalogFails": .appCatalogFails, "appWillNotQuit": .appWillNotQuit, "noticesDenied": .noticesDenied,
            "helperApprovalRefused": .helperApprovalRefused, "helperFails": .helperFails, "purgeableRecoveryUnavailable": .purgeableRecoveryUnavailable,
        ]
        return arguments[i + 1].split(separator: ",").reduce(into: FakeFailures()) { set, name in
            if let f = byName[name.trimmingCharacters(in: .whitespaces)] { set.insert(f) }
        }
    }

    /// `-GlintFakeHelper enabled` starts the fake world's privileged helper in that state (`notRegistered`,
    /// `requiresApproval`, `enabled`, `unavailable`) so the helper's screens can be captured; nil otherwise.
    public static func fakeHelper(arguments: [String] = CommandLine.arguments) -> HelperStatus? {
        guard let i = arguments.firstIndex(of: "-GlintFakeHelper"), i + 1 < arguments.count else { return nil }
        switch arguments[i + 1].lowercased() {
        case "notregistered": return .notRegistered
        case "requiresapproval": return .requiresApproval
        case "enabled": return .enabled
        case "unavailable": return .unavailable(reason: "the app bundle has no helper")
        default: return nil
        }
    }

    /// `-GlintFakePace 400` slows every fake stream to one event per 400 ms so in-between screens can be captured.
    public static func fakeTiming(arguments: [String] = CommandLine.arguments) -> FakeTiming {
        guard let i = arguments.firstIndex(of: "-GlintFakePace"), i + 1 < arguments.count,
              let ms = Int(arguments[i + 1]), ms > 0 else { return .ui }
        return .paced(.milliseconds(ms))
    }

    /// Capture and verification hooks (fake data only, applied by `glintScene`): `-GlintForceReduceMotion YES`,
    /// `-GlintForceReduceTransparency YES`, `-GlintForceIncreaseContrast YES` force the accessibility branches the
    /// system settings would pick (the design system ORs them with the real settings).
    static func forcing(arguments: [String] = CommandLine.arguments) -> GlintAccessibility {
        GlintAccessibility(reduceTransparency: flag("-GlintForceReduceTransparency", arguments),
                           increaseContrast: flag("-GlintForceIncreaseContrast", arguments),
                           reduceMotion: flag("-GlintForceReduceMotion", arguments))
    }

    /// `-GlintPreviewFocus bar.primary` draws the keyboard focus ring on the control with that focus id, so the ring
    /// can be captured without driving the keyboard (fake data only).
    static func previewFocus(arguments: [String] = CommandLine.arguments) -> String? {
        guard let i = arguments.firstIndex(of: "-GlintPreviewFocus"), i + 1 < arguments.count else { return nil }
        let id = arguments[i + 1]
        return id.isEmpty || id.hasPrefix("-") ? nil : id
    }

    /// `-GlintCaptureAppearance dark|light` pins the app's appearance for captures, whatever the Mac's own setting
    /// (fake data only; the shell applies it to every scene when the main window appears, the module capture hooks
    /// apply it to theirs).
    static func captureAppearance(arguments: [String] = CommandLine.arguments) -> NSAppearance? {
        guard let i = arguments.firstIndex(of: "-GlintCaptureAppearance"), i + 1 < arguments.count else { return nil }
        switch arguments[i + 1].lowercased() {
        case "dark": return NSAppearance(named: .darkAqua)
        case "light": return NSAppearance(named: .aqua)
        default: return nil
        }
    }

    private static func flag(_ name: String, _ arguments: [String]) -> Bool {
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return false }
        return ["yes", "1", "true"].contains(arguments[i + 1].lowercased())
    }

    #else
    public static func mode() -> Mode {
        // Never let a developer's old fixture launch fall through into a real scan.
        guard !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("-Glint") }) else {
            Log.app.error("Test launch arguments are unavailable in this build")
            exit(EXIT_FAILURE)
        }
        return .live
    }

    public static func launchModule() -> Module? { nil }
    static func captureAppearance() -> NSAppearance? { nil }
    static func forcing() -> GlintAccessibility { GlintAccessibility() }
    static func previewFocus() -> String? { nil }
    #endif

    public static func makeServices(mode: Mode) -> Services {
        switch mode {
        case .fake:
            #if DEBUG
            Log.app.notice("services: fake set (-GlintFakeData)")
            let world = FakeWorld(failures: fakeFailures())
            if let helper = fakeHelper() { world.setHelperStatus(helper) }
            return Services.fake(timing: fakeTiming(), world: world)
            #else
            preconditionFailure("Fixture services are not part of this build")
            #endif
        case .live:
            let failures = IOPolicy.applyProcessDefaults()
            if !failures.isEmpty { Log.app.error("I/O policies not applied: \(failures.count, privacy: .private)") }
            let environment = EngineEnvironment.live()
            let extra = ProtectedPath.runtime(bundleURL: Bundle.main.bundleURL, attachedImagePaths: [])
            Log.app.notice("services: live set, home \(environment.homePath, privacy: .private)")
            return ServicesFactory.live(environment: environment, catalog: GlintJunkCatalog.catalog.filter {
                $0.id != GlintJunkCatalog.icloudTrashID && $0.id != GlintJunkCatalog.localSnapshotsID
            }, extraProtected: extra)
        }
    }
}
