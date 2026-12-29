// GlintCore model · CleanupSources: the outside facts a few Cleanup categories and the launchd index need beyond the
// file tree: which installed apps are Electron apps (RootSpec.electronCaches) and whether an app with a given bundle
// identifier is installed (BundleProgram resolution in LibraryIndexer).
import Foundation

/// An installed app whose bundle carries `Contents/Frameworks/Electron Framework.framework`.
public struct ElectronApp: Codable, Sendable, Hashable {
    public var bundleID: BundleID
    public var name: String
    public var appPath: String
    public var executableName: String
    /// Names its Application Support folder may have, from the bundle's own Info.plist, in order of evidence:
    /// CFBundleName, CFBundleDisplayName, CFBundleExecutable. The first that exists is the app's folder; when none
    /// exists the app contributes nothing.
    public var supportFolderCandidates: [String]

    public init(bundleID: BundleID, name: String, appPath: String, executableName: String,
                supportFolderCandidates: [String]) {
        self.bundleID = bundleID
        self.name = name
        self.appPath = appPath
        self.executableName = executableName
        self.supportFolderCandidates = supportFolderCandidates
    }

    /// The owner every cache item of this app carries (scan-time smart selection, re-checked before disposal).
    public var ownerHint: OwnerHint {
        OwnerHint(bundleIDs: [bundleID.lowercased()], appNames: [name], executableNames: [executableName])
    }
}

public protocol ElectronAppFinding: Sendable {
    func electronApps() async -> [ElectronApp]
}

/// No Electron apps known: the category reports its roots as absent.
public struct NoElectronApps: ElectronAppFinding {
    public init() {}
    public func electronApps() async -> [ElectronApp] { [] }
}

/// The answer to "is an app with this bundle identifier installed?".
public enum AppLocation: Sendable, Hashable {
    /// Every bundle LaunchServices knows for the identifier.
    case installed([URL])
    /// Neither LaunchServices nor Spotlight knows the identifier.
    case notInstalled
    /// The lookup could not answer (no index, a malformed identifier): never read as "missing".
    case unknown
}

/// Looks an app up by bundle identifier (lowercased, as launchd plists are read).
public typealias AppLocator = @Sendable (BundleID) async -> AppLocation
