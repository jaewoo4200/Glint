import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// Settings › 일반 · 알림: every control writes the key its reader uses, and the running stores see the change.
@Suite("Settings store") struct SettingsStoreTests {
    /// A throwaway defaults domain per test (never the app's own).
    private func defaults() -> UserDefaults { TestDefaults.suite("settings") }

    @Test("fresh defaults: English labels off, reversible disposal, catalog-default scope, Clutter fallbacks")
    func freshDefaults() {
        let d = defaults()
        let services = Services.fake()
        let s = SettingsStore(services: services, defaults: d)
        #expect(!s.showEnglishLabels)
        #expect(s.alwaysTrash && !s.includeTrashInRecommended)
        #expect(s.largeFileThresholdMB == 100 && s.oldFileMonths == 12)
        #expect(!s.lowSpaceAlerts && s.lowSpaceThresholdGB == 20)
        #expect(!s.trashSizeAlerts && s.trashSizeThresholdGB == 5)
        let cleanup = CleanupStore(services: services, defaults: d)
        #expect(s.disabledCategories == cleanup.disabledCategories)
        #expect(s.scanScopeIsDefault)
    }

    @Test("toggles round-trip through UserDefaults under the keys the stores read")
    func togglesRoundTrip() {
        let d = defaults()
        let services = Services.fake()
        let s = SettingsStore(services: services, defaults: d)
        s.showEnglishLabels = true
        s.alwaysTrash = true
        s.includeTrashInRecommended = true
        s.largeFileThresholdMB = 500
        s.oldFileMonths = 24
        s.lowSpaceAlerts = true
        s.lowSpaceThresholdGB = 50
        s.trashSizeAlerts = true
        s.trashSizeThresholdGB = 10

        #expect(d.bool(forKey: SettingsPrefKey.showEnglishLabels.rawValue))
        #expect(d.bool(forKey: PrefKey.alwaysTrash.rawValue))
        #expect(d.bool(forKey: PrefKey.includeTrashInRecommended.rawValue))
        #expect(d.integer(forKey: PrefKey.largeFileThresholdMB.rawValue) == 500)
        #expect(d.integer(forKey: PrefKey.oldFileMonths.rawValue) == 24)
        #expect(d.bool(forKey: SettingsPrefKey.lowSpaceAlerts.rawValue))
        #expect(d.integer(forKey: SettingsPrefKey.lowSpaceThresholdGB.rawValue) == 50)
        #expect(d.bool(forKey: SettingsPrefKey.trashSizeAlerts.rawValue))
        #expect(d.integer(forKey: SettingsPrefKey.trashSizeThresholdGB.rawValue) == 10)

        // What the stores read at launch.
        let cleanup = CleanupStore(services: services, defaults: d)
        #expect(cleanup.alwaysTrash && cleanup.includeTrashInRecommended)
        let clutter = ClutterStore(services: services, defaults: d)
        #expect(clutter.largeThresholdMB == 500 && clutter.oldMonths == 24)

        // A new Settings window reads the same values back.
        let again = SettingsStore(services: services, defaults: d)
        #expect(again.showEnglishLabels && again.alwaysTrash && again.includeTrashInRecommended)
        #expect(again.largeFileThresholdMB == 500 && again.oldFileMonths == 24)
        #expect(again.lowSpaceAlerts && again.lowSpaceThresholdGB == 50)
        #expect(again.trashSizeAlerts && again.trashSizeThresholdGB == 10)

        s.alwaysTrash = false
        #expect(!CleanupStore(services: services, defaults: d).alwaysTrash)
    }

    @Test("changes reach the running Cleanup and Clutter stores without a relaunch")
    func mirrorsIntoRunningStores() {
        let d = defaults()
        let services = Services.fake()
        let cleanup = CleanupStore(services: services, defaults: d)
        let clutter = ClutterStore(services: services, defaults: d)
        let s = SettingsStore(services: services, defaults: d, cleanup: cleanup, clutter: clutter)
        s.alwaysTrash = true
        s.includeTrashInRecommended = true
        s.largeFileThresholdMB = 1_000
        s.oldFileMonths = 6
        #expect(cleanup.alwaysTrash && cleanup.includeTrashInRecommended)
        #expect(clutter.largeThresholdMB == 1_000 && clutter.oldMonths == 6)

        // The running store's value is the one in effect: a new Settings window shows it.
        clutter.largeThresholdMB = 250
        #expect(SettingsStore(services: services, defaults: d, cleanup: cleanup, clutter: clutter).largeFileThresholdMB == 250)
    }

    @Test("스캔 범위 writes the array CleanupStore reads; group switches and reset to defaults")
    func scanScope() {
        let d = defaults()
        let services = Services.fake()
        let s = SettingsStore(services: services, defaults: d)
        let catalogDefaultsOff = Set(s.catalog.filter { !$0.enabledByDefault }.map(\.id))
        #expect(!catalogDefaultsOff.isEmpty)

        s.setEnabled("userLogs", false)
        var cleanup = CleanupStore(services: services, defaults: d)
        #expect(cleanup.disabledCategories == catalogDefaultsOff.union(["userLogs"]))
        #expect(!cleanup.enabledCategories.contains { $0.id == "userLogs" })
        #expect(!s.isEnabled("userLogs") && !s.scanScopeIsDefault)

        s.setEnabled("savedState", true)
        cleanup = CleanupStore(services: services, defaults: d)
        #expect(!cleanup.disabledCategories.contains("savedState"))

        let devCaches = s.groups.first { $0.id == GlintJunkCatalog.Group.devCaches }!
        s.setEnabled(group: devCaches.id, false)
        #expect(s.enabledCount(in: devCaches.id) == 0)
        #expect(CleanupStore(services: services, defaults: d).disabledCategories.isSuperset(of: devCaches.categories.map(\.id)))
        s.setEnabled(group: devCaches.id, true)
        #expect(s.enabledCount(in: devCaches.id) == devCaches.categories.count)

        s.resetScanScope()
        #expect(d.object(forKey: PrefKey.disabledCleanupCategories.rawValue) == nil)
        #expect(s.disabledCategories == catalogDefaultsOff && s.scanScopeIsDefault)
        #expect(CleanupStore(services: services, defaults: d).disabledCategories == catalogDefaultsOff)
    }

    @Test("a scope saved before the known list keeps every newer default-off category switched off")
    func anOldSavedScopeKeepsNewerDefaultOffCategoriesOff() {
        // Arrange: an old save holds the switched-off list only (no list of the categories it knew)
        let d = defaults()
        d.set(["userLogs"], forKey: PrefKey.disabledCleanupCategories.rawValue)

        // Act
        let disabled = CleanupScanScope.disabled(d, catalog: GlintJunkCatalog.catalog)

        // Assert: what arrived later and is off by default did not switch itself on; what the user had on stays on
        #expect(disabled.isSuperset(of: [GlintJunkCatalog.brokenLoginItemsID, GlintJunkCatalog.icloudTrashID,
                                         GlintJunkCatalog.localSnapshotsID, "userLogs"]))
        #expect(!disabled.contains(GlintJunkCatalog.brokenLaunchAgentsID))
    }

    @Test("reload picks up values written elsewhere")
    func reload() {
        let d = defaults()
        let s = SettingsStore(services: Services.fake(), defaults: d)
        d.set(true, forKey: SettingsPrefKey.showEnglishLabels.rawValue)
        // Written as Cleanup writes it (with the catalog it knew), so no newer default-off category is added.
        CleanupScanScope.write(["userCaches"], to: d, catalog: GlintJunkCatalog.catalog)
        d.set(3, forKey: PrefKey.oldFileMonths.rawValue)
        s.reload()
        #expect(s.showEnglishLabels && s.disabledCategories == ["userCaches"] && s.oldFileMonths == 3)
    }

    @Test("groups follow catalog order and every category and group has a Korean name")
    func catalogNames() {
        let s = SettingsStore(services: Services.fake(), defaults: defaults())
        #expect(s.groups.map(\.id) == [GlintJunkCatalog.Group.userJunk, GlintJunkCatalog.Group.developer,
                                       GlintJunkCatalog.Group.system, GlintJunkCatalog.Group.devCaches,
                                       GlintJunkCatalog.Group.trash, GlintJunkCatalog.Group.appData])
        #expect(s.groups.flatMap(\.categories).map(\.id) == s.catalog.map(\.id))
        for def in s.catalog {
            #expect(SettingsCatalogText.name(def.id) != def.id, "no Korean name for \(def.id)")
            #expect(SettingsCatalogText.contents(def.id) != nil, "no contents line for \(def.id)")
            #expect(!SettingsCatalogText.detail(for: def).isEmpty, "no detail line for \(def.id)")
        }
        for group in s.groups { #expect(SettingsCatalogText.groupName(group.id) != group.id) }
        #expect(SettingsCatalogText.detail(for: s.catalog.first { $0.id == "xcodeArchives" }!).contains("자동 선택 안 함"))
    }

    @Test("picker choices keep a stored value that is not one of them; size and month labels")
    func choices() {
        #expect(SettingsDefaults.choices([50, 100, 250], including: 100) == [50, 100, 250])
        #expect(SettingsDefaults.choices([50, 100, 250], including: 300) == [50, 100, 250, 300])
        #expect(SettingsDefaults.megabytesText(250) == "250 MB" && SettingsDefaults.megabytesText(1_000) == "1 GB")
        #expect(SettingsDefaults.monthsText(6) == "6개월" && SettingsDefaults.monthsText(24) == "2년")
    }

    @Test("Settings-local keys do not collide with the shell's PrefKey")
    func keysAreDistinct() {
        let shell = Set(PrefKey.allCases.map(\.rawValue))
        // The Settings keys now live in the shell's PrefKey (same raw values).
        #expect(shell.isSuperset(of: ["ui.showEnglishLabels", "alerts.lowSpace.enabled", "alerts.lowSpace.thresholdGB",
                                      "alerts.trashSize.enabled", "alerts.trashSize.thresholdGB"]))
    }

    @Test("시스템 설정 열기 under 알림 asks the workspace service for the notification settings")
    func openNotificationSettingsCallsTheService() async {
        // Arrange
        let world = FakeWorld()
        let s = SettingsStore(services: .fake(world: world), defaults: defaults())

        // Act
        let opened = await s.openNotificationSettings()

        // Assert
        #expect(opened)
        #expect(world.calls == [.openNotificationSettings])
    }
}
