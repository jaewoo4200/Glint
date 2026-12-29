// GlintCore model · Services: the service container injected into the SwiftUI environment.
//
// One stored property per service protocol, every one required: a factory that leaves a service out does not
// compile. The environment default is the fake set (GlintFakes), so a view that forgets the injection can never
// delete anything. Built by ServicesFactory (live) or Services.fake(...) (GlintFakes).
import Foundation

public struct Services: Sendable {
    public var permissions: any PermissionChecking
    public var workspace: any WorkspaceActions
    public var volumes: any VolumeProviding
    public var junk: any JunkScanning
    public var disk: any DiskScanning
    public var bubbles: any BubbleLayoutComputing
    public var disposal: any Disposing
    public var deletionLog: any DeletionLogging
    public var ignoreList: any IgnoreListStoring
    public var runningApps: any RunningAppsProviding
    public var tools: any ToolRunning
    public var lastScans: any DocumentStoring<[ModuleScanSummary]>
    public var clutter: any ClutterScanning
    /// Derives deletion roots (the home folder, a volume) for stores that need an AllowedRoot for a session.
    public var rootResolver: any RootResolving
    // Applications module.
    public var appCatalog: any AppCataloging
    public var resources: any ResourceFinding
    public var installers: any InstallerFinding
    public var apps: any AppsScanning
    public var uninstaller: any Uninstalling
    public var processes: any AppProcessControlling
    // Performance module.
    public var maintenance: any MaintenanceScanning
    public var loginItems: any LoginItemsManaging
    // Menu bar window and alerts.
    public var vitals: any SystemVitalsProviding
    public var trash: any TrashSizing
    public var notices: any UserNoticePosting
    // Performance module, heavy processes.
    public var processMonitor: any ProcessMonitoring
    // The privileged helper (D8-1) and purgeable space recovery (D8-3).
    public var privileged: any PrivilegedRunning
    public var purgeableRecovery: any PurgeableRecovering
    // The menu bar window's connected Bluetooth devices (D8-2).
    public var connectedDevices: any ConnectedDevicesProviding
    public var security: any SecurityChecking
    public var advisor: any CleanupAdvising
    public var assistantKeys: any AssistantKeyStoring
    /// 설정 › 일반 › Glint 제거.
    public var selfRemoval: any SelfRemoving
    // Clutter module: thumbnails of the similar-images review.
    public var imageThumbnails: any ImageThumbnailing

    public init(permissions: any PermissionChecking, workspace: any WorkspaceActions, volumes: any VolumeProviding,
                junk: any JunkScanning, disk: any DiskScanning, bubbles: any BubbleLayoutComputing,
                disposal: any Disposing, deletionLog: any DeletionLogging, ignoreList: any IgnoreListStoring,
                runningApps: any RunningAppsProviding, tools: any ToolRunning,
                lastScans: any DocumentStoring<[ModuleScanSummary]>, clutter: any ClutterScanning,
                rootResolver: any RootResolving, appCatalog: any AppCataloging, resources: any ResourceFinding,
                installers: any InstallerFinding, apps: any AppsScanning, uninstaller: any Uninstalling,
                processes: any AppProcessControlling, maintenance: any MaintenanceScanning,
                loginItems: any LoginItemsManaging, vitals: any SystemVitalsProviding, trash: any TrashSizing,
                notices: any UserNoticePosting, processMonitor: any ProcessMonitoring, privileged: any PrivilegedRunning,
                purgeableRecovery: any PurgeableRecovering, connectedDevices: any ConnectedDevicesProviding,
                security: any SecurityChecking, advisor: any CleanupAdvising, assistantKeys: any AssistantKeyStoring,
                selfRemoval: any SelfRemoving, imageThumbnails: any ImageThumbnailing) {
        self.permissions = permissions
        self.workspace = workspace
        self.volumes = volumes
        self.junk = junk
        self.disk = disk
        self.bubbles = bubbles
        self.disposal = disposal
        self.deletionLog = deletionLog
        self.ignoreList = ignoreList
        self.runningApps = runningApps
        self.tools = tools
        self.lastScans = lastScans
        self.clutter = clutter
        self.rootResolver = rootResolver
        self.appCatalog = appCatalog
        self.resources = resources
        self.installers = installers
        self.apps = apps
        self.uninstaller = uninstaller
        self.processes = processes
        self.maintenance = maintenance
        self.loginItems = loginItems
        self.vitals = vitals
        self.trash = trash
        self.notices = notices
        self.processMonitor = processMonitor
        self.privileged = privileged
        self.purgeableRecovery = purgeableRecovery
        self.connectedDevices = connectedDevices
        self.security = security
        self.advisor = advisor
        self.assistantKeys = assistantKeys
        self.selfRemoval = selfRemoval
        self.imageThumbnails = imageThumbnails
    }
}

/// The one safety-policy capability stores may call directly: naming a root kind and getting the derived root.
public protocol RootResolving: Sendable {
    func resolveRoot(_ kind: RootKind) async -> Result<AllowedRoot, Refusal>
    /// Volumes are known only asynchronously: tell the policy which non-boot volumes are mounted so it can derive
    /// `.diskMapVolume` roots and apply the per-volume deny list.
    func updateVolumes(_ targets: [ScanTarget]) async
}

extension SafetyPolicy: RootResolving {
    public func resolveRoot(_ kind: RootKind) async -> Result<AllowedRoot, Refusal> { makeRoot(kind) }
    public func updateVolumes(_ targets: [ScanTarget]) async { registerVolumes(targets) }
}
