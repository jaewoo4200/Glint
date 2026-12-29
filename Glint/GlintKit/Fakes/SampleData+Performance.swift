// GlintFakes · SampleData+Performance: the sample Mac's login-item picture beyond the launchd plists already in the
// tree: SMAppService items inside installed app bundles, classic session login items, the launchd disabled list and
// which loaded jobs are running. User launch agents come from `launchdPlists` (the same plists the Applications
// fakes classify), so both modules describe one machine.
//
// Public API:
//   SampleAppService                        one SMAppService agent / daemon / login-item helper inside an app bundle
//   SampleData.appServices / classicLoginItems / disabledLaunchdLabels   (stored on SampleData)
import Foundation
import GlintCore

public struct SampleAppService: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable { case agent, daemon, loginItemHelper }

    public var label: String
    public var appPath: String         // one of SampleData.apps
    public var kind: Kind
    public var relativePath: String    // "Contents/Library/LaunchAgents/x.plist" or "Contents/Library/LoginItems/X.app"
    /// Registered with launchd (System Settings shows it on); the disabled list and the running set refine it.
    public var isRegistered: Bool
    public var isRunning: Bool

    public init(label: String, appPath: String, kind: Kind, relativePath: String, isRegistered: Bool, isRunning: Bool = false) {
        self.label = label
        self.appPath = appPath
        self.kind = kind
        self.relativePath = relativePath
        self.isRegistered = isRegistered
        self.isRunning = isRunning
    }

    public var domain: LaunchdDomain { kind == .daemon ? .system : .gui(uid: 0) }
}

extension SampleData {
    static func standardAppServices() -> [SampleAppService] {
        [
            SampleAppService(label: "com.kakao.KakaoTalkMac.KakaoTalkHelper", appPath: "/Applications/KakaoTalk.app", kind: .loginItemHelper,
                             relativePath: "Contents/Library/LoginItems/KakaoTalkHelper.app", isRegistered: true),
            SampleAppService(label: "com.docker.helper", appPath: "/Applications/Docker.app", kind: .agent,
                             relativePath: "Contents/Library/LaunchAgents/com.docker.helper.plist", isRegistered: true, isRunning: true),
            SampleAppService(label: "com.tinyspeck.slackmacgap.ShipIt", appPath: "/Applications/Slack.app", kind: .agent,
                             relativePath: "Contents/Library/LaunchAgents/com.tinyspeck.slackmacgap.ShipIt.plist", isRegistered: false),
            SampleAppService(label: "us.zoom.ZoomDaemon", appPath: "/Applications/zoom.us.app", kind: .daemon,
                             relativePath: "Contents/Library/LaunchDaemons/us.zoom.ZoomDaemon.plist", isRegistered: true, isRunning: true),
        ]
    }

    static func standardClassicLoginItems() -> [ClassicLoginItem] {
        [
            ClassicLoginItem(itemID: 1_001, name: "Figma", url: URL(filePath: "/Applications/Figma.app", directoryHint: .isDirectory)),
            ClassicLoginItem(itemID: 1_002, name: "카카오톡", url: URL(filePath: "/Applications/KakaoTalk.app", directoryHint: .isDirectory)),
            ClassicLoginItem(itemID: 1_003, name: "Old Launcher", url: nil),
        ]
    }

    /// Switched off in System Settings (launchd's disabled list): the Slack updater agent.
    static func standardDisabledLaunchdLabels() -> Set<String> { ["com.tinyspeck.slackmacgap.ShipIt"] }
}
