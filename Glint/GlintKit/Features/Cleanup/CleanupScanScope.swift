import Foundation
import GlintCore

/// Settings › 스캔 범위 as UserDefaults keeps it: the categories switched off, plus the catalog ids that list was
/// written against. Cleanup and Settings both read and write it here, so they always agree.
///
/// A catalog category added after the scope was saved is not in the saved list, so on its own it would read as
/// switched on. That is right for a new category that is on by default, and wrong for one that is off by default
/// (iCloud 휴지통, 로컬 스냅샷: irreversible): such a category stays off until the user switches it on. A scope saved
/// before the known list existed counts every category except `introducedWithKnownList` as known.
enum CleanupScanScope {
    /// Categories added together with the known list (2026-11-14) or after it. A scope saved without a known list
    /// predates them all, so it must not read them as categories the user left switched on. EVERY category added to
    /// the catalog from now on belongs here (2026-11-16: 대상이 없는 로그인 항목).
    static let introducedWithKnownList: Set<String> = [
        GlintJunkCatalog.icloudTrashID, GlintJunkCatalog.electronCachesID, GlintJunkCatalog.localSnapshotsID,
        GlintJunkCatalog.brokenLoginItemsID,
    ]

    static func defaultDisabled(_ catalog: [JunkCategoryDefinition]) -> Set<String> {
        Set(catalog.filter { !$0.enabledByDefault }.map(\.id))
    }

    /// The switched-off categories in effect.
    static func disabled(_ defaults: UserDefaults, catalog: [JunkCategoryDefinition]) -> Set<String> {
        guard let saved = defaults.stringArray(forKey: PrefKey.disabledCleanupCategories.rawValue) else {
            return defaultDisabled(catalog)
        }
        let known = defaults.stringArray(forKey: PrefKey.knownCleanupCategories.rawValue).map(Set.init)
            ?? Set(catalog.map(\.id)).subtracting(introducedWithKnownList)
        let unknownOff = catalog.filter { !$0.enabledByDefault && !known.contains($0.id) }.map(\.id)
        return Set(saved).union(unknownOff)
    }

    /// Saves the switched-off set together with the catalog it was chosen from.
    static func write(_ disabled: Set<String>, to defaults: UserDefaults, catalog: [JunkCategoryDefinition]) {
        defaults.set(Array(disabled).sorted(), forKey: PrefKey.disabledCleanupCategories.rawValue)
        defaults.set(catalog.map(\.id).sorted(), forKey: PrefKey.knownCleanupCategories.rawValue)
    }

    /// Back to the catalog's defaults (both keys removed, so a later catalog default change applies too).
    static func reset(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: PrefKey.disabledCleanupCategories.rawValue)
        defaults.removeObject(forKey: PrefKey.knownCleanupCategories.rawValue)
    }
}
