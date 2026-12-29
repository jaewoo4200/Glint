import Foundation
import GlintCore
import Observation

/// Settings › 일반 · 알림: every preference the Settings scene edits. Values persist in UserDefaults under the keys the
/// stores read (`PrefKey`) or the Settings-local keys (`SettingsPrefKey`). CleanupStore and ClutterStore cache some of
/// these at init, so a change is mirrored into the running stores too and applies to the next scan without a relaunch.
@Observable
public final class SettingsStore {
    /// One catalog group (시스템 정크, 개발자 캐시, …) in catalog order.
    public struct CategoryGroup: Identifiable, Equatable {
        public var id: String
        public var categories: [JunkCategoryDefinition]
    }

    public var showEnglishLabels: Bool {
        didSet { defaults.set(showEnglishLabels, forKey: SettingsPrefKey.showEnglishLabels.rawValue) }
    }
    public var preset: CleanupPreset {
        didSet {
            defaults.set(preset.rawValue, forKey: CleanupPreset.key)
            cleanup?.preset = preset
            alwaysTrash = preset == .safe
            if preset != .advanced { includeTrashInRecommended = false }
        }
    }
    public var alwaysTrash: Bool {
        didSet {
            defaults.set(alwaysTrash, forKey: PrefKey.alwaysTrash.rawValue)
            cleanup?.alwaysTrash = alwaysTrash
        }
    }
    public var includeTrashInRecommended: Bool {
        didSet {
            defaults.set(includeTrashInRecommended, forKey: PrefKey.includeTrashInRecommended.rawValue)
            cleanup?.includeTrashInRecommended = includeTrashInRecommended
        }
    }
    public var largeFileThresholdMB: Int {
        didSet {
            defaults.set(largeFileThresholdMB, forKey: PrefKey.largeFileThresholdMB.rawValue)
            clutter?.largeThresholdMB = largeFileThresholdMB
        }
    }
    public var oldFileMonths: Int {
        didSet {
            defaults.set(oldFileMonths, forKey: PrefKey.oldFileMonths.rawValue)
            clutter?.oldMonths = oldFileMonths
        }
    }
    /// 앱 › 안 쓰는 앱 기준 (days without use); the Applications store reads it at every scan.
    public var unusedAppDays: Int {
        didSet {
            defaults.set(unusedAppDays, forKey: PrefKey.unusedAppDays.rawValue)
            applications?.unusedDays = unusedAppDays
        }
    }
    public var lowSpaceAlerts: Bool {
        didSet { defaults.set(lowSpaceAlerts, forKey: SettingsPrefKey.lowSpaceAlerts.rawValue) }
    }
    public var lowSpaceThresholdGB: Int {
        didSet { defaults.set(lowSpaceThresholdGB, forKey: SettingsPrefKey.lowSpaceThresholdGB.rawValue) }
    }
    public var trashSizeAlerts: Bool {
        didSet { defaults.set(trashSizeAlerts, forKey: SettingsPrefKey.trashSizeAlerts.rawValue) }
    }
    public var trashSizeThresholdGB: Int {
        didSet { defaults.set(trashSizeThresholdGB, forKey: SettingsPrefKey.trashSizeThresholdGB.rawValue) }
    }
    /// Category ids switched off in 스캔 범위: the same array `CleanupStore.disabledCategories` reads.
    public private(set) var disabledCategories: Set<String>

    public let catalog: [JunkCategoryDefinition]
    public let groups: [CategoryGroup]

    @ObservationIgnored private let services: Services
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let cleanup: CleanupStore?
    @ObservationIgnored private let clutter: ClutterStore?
    @ObservationIgnored private let applications: ApplicationsStore?

    /// - Parameters:
    ///   - cleanup, clutter, applications: the running stores to keep in step (the app passes AppModel's; tests may pass nil).
    public init(services: Services, defaults: UserDefaults = .standard, cleanup: CleanupStore? = nil,
                clutter: ClutterStore? = nil, applications: ApplicationsStore? = nil) {
        self.services = services
        self.defaults = defaults
        self.cleanup = cleanup
        self.clutter = clutter
        self.applications = applications
        catalog = services.junk.catalog
        var order: [String] = []
        for def in catalog where !order.contains(def.group) { order.append(def.group) }
        groups = order.map { g in CategoryGroup(id: g, categories: services.junk.catalog.filter { $0.group == g }) }
        let read = Self.read(defaults: defaults, catalog: catalog, cleanup: cleanup, clutter: clutter, applications: applications)
        showEnglishLabels = read.showEnglishLabels
        preset = CleanupPreset.read(defaults)
        alwaysTrash = read.alwaysTrash
        includeTrashInRecommended = read.includeTrashInRecommended
        largeFileThresholdMB = read.largeFileThresholdMB
        oldFileMonths = read.oldFileMonths
        unusedAppDays = read.unusedAppDays
        lowSpaceAlerts = read.lowSpaceAlerts
        lowSpaceThresholdGB = read.lowSpaceThresholdGB
        trashSizeAlerts = read.trashSizeAlerts
        trashSizeThresholdGB = read.trashSizeThresholdGB
        disabledCategories = read.disabled
    }

    private struct Snapshot {
        var showEnglishLabels, alwaysTrash, includeTrashInRecommended, lowSpaceAlerts, trashSizeAlerts: Bool
        var largeFileThresholdMB, oldFileMonths, unusedAppDays, lowSpaceThresholdGB, trashSizeThresholdGB: Int
        var disabled: Set<String>
    }

    /// The values in effect: a running store's cached value wins over the file (it is what the next scan uses).
    private static func read(defaults: UserDefaults, catalog: [JunkCategoryDefinition], cleanup: CleanupStore?,
                             clutter: ClutterStore?, applications: ApplicationsStore? = nil) -> Snapshot {
        func int(_ key: String, _ fallback: Int) -> Int {
            let v = defaults.integer(forKey: key)
            return v > 0 ? v : fallback
        }
        return Snapshot(
            showEnglishLabels: defaults.bool(forKey: SettingsPrefKey.showEnglishLabels.rawValue),
            alwaysTrash: cleanup?.alwaysTrash ?? (defaults.object(forKey: PrefKey.alwaysTrash.rawValue) as? Bool ?? true),
            includeTrashInRecommended: cleanup?.includeTrashInRecommended
                ?? defaults.bool(forKey: PrefKey.includeTrashInRecommended.rawValue),
            lowSpaceAlerts: defaults.bool(forKey: SettingsPrefKey.lowSpaceAlerts.rawValue),
            trashSizeAlerts: defaults.bool(forKey: SettingsPrefKey.trashSizeAlerts.rawValue),
            largeFileThresholdMB: clutter?.largeThresholdMB
                ?? int(PrefKey.largeFileThresholdMB.rawValue, SettingsDefaults.largeFileThresholdMB),
            oldFileMonths: clutter?.oldMonths ?? int(PrefKey.oldFileMonths.rawValue, SettingsDefaults.oldFileMonths),
            unusedAppDays: applications?.unusedDays ?? int(PrefKey.unusedAppDays.rawValue, SettingsDefaults.unusedAppDays),
            lowSpaceThresholdGB: int(SettingsPrefKey.lowSpaceThresholdGB.rawValue, SettingsDefaults.lowSpaceThresholdGB),
            trashSizeThresholdGB: int(SettingsPrefKey.trashSizeThresholdGB.rawValue, SettingsDefaults.trashSizeThresholdGB),
            disabled: CleanupScanScope.disabled(defaults, catalog: catalog))
    }

    /// Re-reads every value (the Settings window was reopened; another screen may have written in the meantime).
    /// Assigning re-writes the same value, which is harmless.
    public func reload() {
        let r = Self.read(defaults: defaults, catalog: catalog, cleanup: cleanup, clutter: clutter, applications: applications)
        if showEnglishLabels != r.showEnglishLabels { showEnglishLabels = r.showEnglishLabels }
        if alwaysTrash != r.alwaysTrash { alwaysTrash = r.alwaysTrash }
        if includeTrashInRecommended != r.includeTrashInRecommended { includeTrashInRecommended = r.includeTrashInRecommended }
        if largeFileThresholdMB != r.largeFileThresholdMB { largeFileThresholdMB = r.largeFileThresholdMB }
        if oldFileMonths != r.oldFileMonths { oldFileMonths = r.oldFileMonths }
        if unusedAppDays != r.unusedAppDays { unusedAppDays = r.unusedAppDays }
        if lowSpaceAlerts != r.lowSpaceAlerts { lowSpaceAlerts = r.lowSpaceAlerts }
        if lowSpaceThresholdGB != r.lowSpaceThresholdGB { lowSpaceThresholdGB = r.lowSpaceThresholdGB }
        if trashSizeAlerts != r.trashSizeAlerts { trashSizeAlerts = r.trashSizeAlerts }
        if trashSizeThresholdGB != r.trashSizeThresholdGB { trashSizeThresholdGB = r.trashSizeThresholdGB }
        disabledCategories = r.disabled
    }

    // MARK: 스캔 범위

    public func isEnabled(_ id: String) -> Bool { !disabledCategories.contains(id) }

    public func setEnabled(_ id: String, _ on: Bool) {
        var next = disabledCategories
        if on { next.remove(id) } else { next.insert(id) }
        writeDisabled(next)
    }

    public func setEnabled(group: String, _ on: Bool) {
        let ids = catalog.filter { $0.group == group }.map(\.id)
        var next = disabledCategories
        if on { next.subtract(ids) } else { next.formUnion(ids) }
        writeDisabled(next)
    }

    public func enabledCount(in group: String) -> Int {
        catalog.filter { $0.group == group && isEnabled($0.id) }.count
    }

    /// Back to the catalog's defaults (the key is removed, so a later catalog default change applies too).
    public func resetScanScope() {
        CleanupScanScope.reset(defaults)
        disabledCategories = CleanupScanScope.defaultDisabled(catalog)
    }

    public var scanScopeIsDefault: Bool {
        disabledCategories == CleanupScanScope.defaultDisabled(catalog)
    }

    private func writeDisabled(_ next: Set<String>) {
        disabledCategories = next
        CleanupScanScope.write(next, to: defaults, catalog: catalog)
    }

    // MARK: 권한

    /// System Settings › Privacy & Security › Full Disk Access. False when neither link opened.
    @discardableResult
    public func openFullDiskAccessSettings() async -> Bool {
        await services.workspace.openFullDiskAccessSettings()
    }

    /// System Settings › 알림 on Glint's own page (설정 › 알림 when macOS was told no). False when the link did not open.
    @discardableResult
    public func openNotificationSettings() async -> Bool {
        await services.workspace.openNotificationSettings()
    }
}
