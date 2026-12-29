import Foundation

/// Preference keys (UserDefaults). One place, so the Settings screens, the stores and the app delegate agree.
public enum PrefKey: String, CaseIterable {
    case look = "ui.look"
    case showMenuBarExtra = "menuBar.enabled"
    case alwaysTrash = "disposal.alwaysTrash"
    case includeTrashInRecommended = "cleanup.includeTrashInRecommended"
    case disabledCleanupCategories = "cleanup.disabledCategories"
    /// The catalog ids the saved `disabledCleanupCategories` was written against (CleanupScanScope): a category added
    /// later that is off by default stays off for a scope saved before it existed.
    case knownCleanupCategories = "cleanup.knownCategories"
    case unusedAppDays = "apps.unusedDays"
    case largeFileThresholdMB = "clutter.largeThresholdMB"
    case oldFileMonths = "clutter.oldMonths"
    /// "영어 병기": the English name next to Korean module labels and eyebrows. Off by default (DESIGN.md §5).
    case showEnglishLabels = "ui.showEnglishLabels"
    /// Alerts: low free space and Trash size, with GB thresholds. AlertsStore's background monitor posts the notices
    /// from these, and the menu bar wells read the thresholds.
    case lowSpaceAlerts = "alerts.lowSpace.enabled"
    case lowSpaceThresholdGB = "alerts.lowSpace.thresholdGB"
    case trashSizeAlerts = "alerts.trashSize.enabled"
    case trashSizeThresholdGB = "alerts.trashSize.thresholdGB"
}
