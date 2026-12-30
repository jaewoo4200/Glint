// GlintCore composition · ServicesFactory: the one place the live engines and Platform services are wired together.
// The app calls `live(...)` once at launch; tests and previews use Services.fake(...) from GlintFakes.
import AppKit
import struct GlintAutomationCore.StorageCleaner
import Foundation
import ServiceManagement

public enum ServicesFactory {
    /// Every live service over one SafetyPolicy, one deletion log, one ignore list and one running-apps source.
    ///
    /// Traps in a test process: the stores live in the real Application Support folder and WorkspaceService drives
    /// the real NSWorkspace, so a test must never build this set (EngineEnvironment.live() would trap as well).
    /// The policy starts with no volume mounts; Disk Map roots on other volumes need a policy rebuilt from
    /// `VolumeProviding.scanTargets()` (see the report on SafetyPolicy.volumeMounts).
    /// - Parameter disposalSettings: read at every plan (the "always Trash" preference lives in GlintFeatures).
    public static func live(environment: EngineEnvironment, catalog: [JunkCategoryDefinition],
                            extraProtected: [ProtectedPath],
                            disposalSettings: @escaping @Sendable () -> DisposalSettings = { DisposalSettings() }) -> Services {
        precondition(!environment.isTestProcess, "ServicesFactory.live in a test process: use Services.fake(...)")

        let policy = SafetyPolicy(environment: environment,
                                  catalog: RootCatalog(junkRoots: catalog.rootCatalog),
                                  extraProtected: extraProtected)
        let runningApps = RunningAppsService()
        // One classic login-item list for 성능's rows, 정리's broken entries (through the tool runner) and uninstalls.
        let classic = ClassicLoginItemsService()
        let tools = ToolRunner(home: environment.home, classic: classic)
        let deletionLog = JSONLDeletionLog(directory: AppPaths.deletionLogDirectory)
        let ignoreList = IgnoreListStore(url: AppPaths.ignoreList)
        // One helper client for every privileged step: the disposal engine's helper route (system caches), maintenance,
        // system-scope login items and the uninstaller's route share it.
        let privileged = HelperClient()
        let review: InstallerReviewFactory = { StorageCleaner().installerReview(minimumDays: 30) }
        let disposal = DisposalEngine(policy: policy, ignoreStore: ignoreList, log: deletionLog,
                                      runningApps: runningApps, tools: tools, privileged: privileged,
                                      installerReview: review, currentPreset: { CleanupPreset.read(.standard) })
        let permissions = PermissionService(environment: environment)

        // Applications module.
        let appCatalog = AppCatalogService(environment: environment)
        let catalogCache = JSONDocumentStore<AppCatalogCache>(url: AppPaths.appCatalogCache,
                                                              defaultValue: AppCatalogCache(apps: [], lastSeen: [:]))
        let indexer = LibraryIndexer(environment: environment, bomLister: ReceiptService.bomLister,
                                     appLocator: { await AppLookupService.locate(bundleID: $0) })
        let resources = ResourceFinder(policy: policy, environment: environment, indexer: indexer,
                                       fullDiskAccess: { await permissions.fullDiskAccess() },
                                       appExists: { await AppLookupService.appExists(bundleID: $0) },
                                       lastSeen: { (try? await catalogCache.load())?.lastSeen ?? [:] })
        let installers = InstallerFinder(policy: policy, review: review, appNames: { appCatalog.list().map(\.name) })
        let processes = AppProcessController()
        let hasHelper = HelperClient.bundleHasHelper(Bundle.main.bundleURL)
        let privilegedRoute = PrivilegedRouter(privileged: privileged,
                                               helper: HelperRemover(privileged: privileged, home: environment.homePath),
                                               fallback: FinderTrashService(home: environment.homePath),
                                               isHelperEnabled: Self.isHelperEnabled)
        let uninstaller = Uninstaller(policy: policy, environment: environment, disposal: disposal, processes: processes,
                                      tools: tools, log: deletionLog, ignoreStore: ignoreList,
                                      privileged: hasHelper ? privilegedRoute : nil, classic: classic, settings: disposalSettings)

        // Performance module.
        let loginItems = LoginItemsEngine(environment: environment, policy: policy, tools: tools, disposal: disposal,
                                          ignoreStore: ignoreList, classic: classic, privileged: privileged,
                                          installedApps: { appCatalog.list().map { LoginItemRules.AppRef(url: $0.url, name: $0.name, bundleID: $0.bundleID) } },
                                          settings: disposalSettings)
        let purgeableRecovery = PurgeableSpaceRecovery()
        let maintenance = MaintenanceScanner(tools: tools, privileged: privileged, recovery: hasHelper ? purgeableRecovery : nil, allowSnapshots: hasHelper)
        let assistantKeys = AssistantKeychain()
        let notices = UserNoticeCenter()
        let selfRemoval = SelfRemover(environment: environment, paths: SelfRemovalPaths(
                                          bundleID: AppPaths.bundleID, homePath: environment.homePath,
                                          bundlePath: Bundle.main.bundleURL.path(percentEncoded: false)),
                                      privileged: privileged, keys: assistantKeys, notices: notices,
                                      trash: SelfRemover.systemTrash, clearPreferences: Self.clearPreferences,
                                      quit: Self.quitApp, prepareForQuit: Self.prepareForQuit)

        return Services(
            permissions: permissions,
            workspace: WorkspaceService(),
            volumes: VolumeService(changes: VolumeChangeMonitor.stream),
            junk: JunkScanner(catalog: catalog, policy: policy, runningApps: runningApps, deletionLog: deletionLog, tools: tools,
                              electronApps: ElectronAppFinder(environment: environment), privileged: privileged),
            disk: DiskScanner(policy: policy),
            bubbles: CirclePacker(),
            disposal: disposal,
            deletionLog: deletionLog,
            ignoreList: ignoreList,
            runningApps: runningApps,
            tools: tools,
            lastScans: JSONDocumentStore<[ModuleScanSummary]>(url: AppPaths.lastScans, defaultValue: []),
            clutter: ClutterScanner(policy: policy, fullDiskAccess: { await permissions.fullDiskAccess() },
                                    runningApps: runningApps,
                                    cacheURL: AppPaths.supportDirectory.appending(path: "clutter-digests-v1.json")),
            rootResolver: policy,
            appCatalog: appCatalog,
            resources: resources,
            installers: installers,
            apps: AppsScanner(catalog: appCatalog, resources: resources, installers: installers, cache: catalogCache),
            uninstaller: uninstaller,
            processes: processes,
            maintenance: maintenance,
            loginItems: loginItems,
            vitals: SystemVitalsService(),
            trash: TrashSizer(environment: environment),
            notices: notices,
            processMonitor: ProcessMonitorService(),
            privileged: privileged,
            purgeableRecovery: purgeableRecovery,
            connectedDevices: BluetoothDevicesService(),
            security: SecurityStatusService(), advisor: CleanupAdvisorService(), assistantKeys: assistantKeys,
            selfRemoval: selfRemoval, imageThumbnails: ImageThumbnailService())
    }

    /// Glint's own preferences domain (self removal, before its plist goes to the Trash). Never in a test process.
    @Sendable static func clearPreferences() async {
        await PreferencesDomainClearing.live()
    }

    /// The last step of a self removal that left nothing behind: the process-local removal flag, windows made
    /// non-restorable, then terminate (SelfRemovalQuit). Never in a test process.
    @Sendable static func quitApp() async {
        await SelfRemovalQuit.live()
    }

    /// Before a self removal moves the saved window state: restoration off, so AppKit does not write it back while
    /// the run goes on (SelfRemovalQuit.prepare). Never in a test process.
    @Sendable static func prepareForQuit() async {
        await SelfRemovalQuit.live.prepare()
    }

    /// The helper's state without awaiting (the uninstall plan names its route synchronously): the same two checks
    /// as `HelperClient.status()`.
    @Sendable static func isHelperEnabled() -> Bool {
        guard HelperClient.bundleHasHelper(Bundle.main.bundleURL) else { return false }
        return SMAppService.daemon(plistName: GlintHelper.plistName).status == .enabled
    }
}
