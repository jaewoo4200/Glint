import Foundation
import GlintCore
import Observation

/// Settings › Ignore list: the rules every scan and disposal honours. Fails closed: when the file cannot be loaded,
/// `unavailable` is set until it is reset or fixed. Meanwhile DisposalEngine refuses every plan (it reloads the list
/// itself), and the shell turns off the run pill of every module that disposes (`AppModel.disposalLocked`; the shell
/// reloads this store whenever a module's results come in, so the lock follows the file). Screens' own retry buttons
/// still reach the engine, which refuses them.
@Observable
public final class IgnoreListStore {
    public private(set) var rules: [IgnoreRule] = []
    public private(set) var missing: Set<UUID> = []
    public private(set) var unavailable: GlintError?
    /// The last add / remove / reset that failed (shown under the list); cleared by the next successful change.
    public private(set) var actionError: GlintError?
    public var filterModule: Module?

    private let services: Services

    public init(services: Services) { self.services = services }

    public var visibleRules: [IgnoreRule] {
        (filterModule.map { m in rules.filter { $0.addedFrom == m } } ?? rules).sorted { $0.addedAt > $1.addedAt }
    }

    /// Modules that added at least one rule, in sidebar order (the filter menu and "모두 지우기" offer only these).
    public var modulesWithRules: [Module] {
        Module.allCases.filter { m in rules.contains { $0.addedFrom == m } }
    }

    public func count(from module: Module) -> Int { rules.filter { $0.addedFrom == module }.count }

    public func rules(from module: Module) -> [IgnoreRule] {
        rules.filter { $0.addedFrom == module }.sorted { $0.addedAt > $1.addedAt }
    }

    public func load() async {
        do {
            rules = try await services.ignoreList.load().rules
            unavailable = nil
            missing = await services.ignoreList.missingTargets()
        } catch {
            unavailable = error   // typed: IgnoreListStoring.load throws GlintError
        }
        if let filter = filterModule, !rules.contains(where: { $0.addedFrom == filter }) { filterModule = nil }
    }

    public func add(_ target: IgnoreTarget, from module: Module, note: String? = nil) async {
        do {
            try await services.ignoreList.add([IgnoreRule(addedFrom: module, target: target, note: note)])
            actionError = nil
        } catch { actionError = error }
        await load()
    }

    public func remove(_ ids: Set<UUID>) async {
        guard !ids.isEmpty else { return }
        do {
            try await services.ignoreList.remove(ids: ids)
            actionError = nil
        } catch { actionError = error }
        await load()
    }

    public func removeAll(from module: Module) async {
        do {
            try await services.ignoreList.removeAll(addedFrom: module)
            actionError = nil
        } catch { actionError = error }
        await load()
    }

    /// The only way out of the fail-closed state: start over with an empty list. The unreadable file is kept aside
    /// by the store (*.corrupt-<ts>), never deleted.
    public func reset() async {
        do {
            try await services.ignoreList.reset()
            actionError = nil
        } catch { actionError = error }
        await load()
    }

    // MARK: Presentation

    /// One line naming what the rule covers (Korean, no particles that depend on the value).
    public func describe(_ rule: IgnoreRule) -> String {
        switch rule.target {
        case .path(let p): p
        case .bundleID(let b): b
        case .category(let c): SettingsCatalogText.name(c)
        case .namePattern(let n): Self.patternText(n)
        }
    }

    /// Short title for a row: the item's own name, the bundle id, the category name or the pattern.
    public func title(_ rule: IgnoreRule) -> String {
        switch rule.target {
        case .path(let p): (p as NSString).lastPathComponent.isEmpty ? p : (p as NSString).lastPathComponent
        default: describe(rule)
        }
    }

    /// What kind of rule this is, for the line under the title.
    public func kindText(_ rule: IgnoreRule) -> String {
        switch rule.target {
        case .path: L("폴더 또는 파일", "Folder or file")
        case .bundleID: L("앱", "Apps")
        case .category: L("정리 카테고리", "Cleanup category")
        case .namePattern: L("이름 규칙 · 모든 위치", "Name rule · All locations")
        }
    }

    static func patternText(_ n: NamePattern) -> String {
        switch n.kind {
        case .exact: L("이름: \(n.value)", "Name · \(n.value)")
        case .prefix: L("이름 시작: \(n.value)", "Starts with \(n.value)")
        case .suffix: L("이름 끝: \(n.value)", "Ends with \(n.value)")
        case .contains: L("이름 포함: \(n.value)", "Contains \(n.value)")
        }
    }
}
