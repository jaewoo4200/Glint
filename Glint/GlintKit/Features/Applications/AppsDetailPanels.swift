import AppKit
import GlintCore
import SwiftUI

/// Which badges a review-table row shows beside its name, and in what form. The table's name cell (GlintReviewNameCell,
/// design system) lays the name and every badge it is given in one line, and the badges never shrink: two or three of
/// them in a 300–440 pt column squeezed the name to "Q…ired", "c" or nothing, on the rows whose checkboxes decide what
/// goes to the Trash (§10.5: line 1 = name + badges). Until the cell gives the name the priority itself (request filed),
/// the panels hand it the badges that fit, measured against the name's real width:
/// - every badge while they all fit beside the whole name (a short name keeps all of them, as before any fitting);
/// - else the status badge (a lock reason, shared with other apps, administrator, mounted) first and always: in its
///   words while the name keeps `statusNameRoom`, else in its shorter words, else as its symbol alone. A locked row's
///   status gives way instead of shrinking to a symbol: its lock glyph and its checkbox's tooltip already say why;
/// - then the other badges in their order (the kind, then the confidence), each while the name keeps `nameRoom`,
///   stopping at the first that does not fit, so a column never shows the kind on one row and the confidence on the
///   next.
/// What a row leaves out stays on its other line and in the detail header (the path, the app's own badges).
@MainActor
enum AppsBadgeFit {
    /// The table's other columns (checkbox 22, 크기 70, 수정일 92) with the inset style's row insets, the cell spacing
    /// and the name cell's padding: the name cell measured 180 pt in a 447 pt panel and 89 pt in a 357 pt one
    /// (captures of 2026-11-03).
    static let otherColumns: CGFloat = 268
    /// A locked row's lock glyph and its gap.
    static let lockWidth: CGFloat = 16
    /// The cell's gap before each badge.
    static let gap: CGFloat = 6
    /// What a long name keeps before a kind or a confidence badge shows: enough to tell one file from its neighbour
    /// ("com.micro…helper", "UBF8T…Office").
    static let nameRoom: CGFloat = 96
    /// What a long name keeps before the status badge gives up its words for shorter ones or its symbol.
    static let statusNameRoom: CGFloat = 72

    /// The row's status badge: its index in the badges, and shorter words for a narrow row ("공유 1개" for "다른 앱과
    /// 공유 1개"; nil when the words are short already).
    struct Status {
        var index: Int
        var short: String?
    }

    /// GlintBadge's metrics: Typography.badge (11.5 pt semibold rounded), 6 pt sides, a 9.5 pt glyph + 3 pt gap
    /// (measured: "관리자 필요" with its glyph is 76 pt, "앱 본체" 44 pt).
    private static let badgeFont: NSFont = {
        let base = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 11.5) } ?? base
    }()
    /// The name's font (Typography.body).
    private static let nameFont = NSFont.systemFont(ofSize: 13, weight: .regular)

    static func width(_ badge: GlintBadgeSpec) -> CGFloat {
        if badge.text.isEmpty { return 12 + 13 }   // the glyph alone: sides, glyph and the empty label's gap
        let text = ceil((badge.text as NSString).size(withAttributes: [.font: badgeFont]).width)
        return text + 12 + (badge.symbol == nil ? 0 : 11.5)
    }

    static func width(name: String) -> CGFloat {
        ceil((name as NSString).size(withAttributes: [.font: nameFont]).width)
    }

    /// The badges (in display order, each in the form it fits in) a row named `name` shows in a table `panelWidth`
    /// wide. `order`: the other badges' indices, most telling first. Every badge before the panel has been measured.
    static func fit(_ badges: [GlintBadgeSpec], name: String, status: Status?, order: [Int], panelWidth: CGFloat,
                    locked: Bool) -> [GlintBadgeSpec] {
        guard panelWidth > 0 else { return badges }
        let cell = panelWidth - otherColumns - (locked ? lockWidth : 0)
        let nameWidth = width(name: name)
        if nameWidth + badges.reduce(0, { $0 + width($1) + gap }) <= cell { return badges }
        var shown: [Int: GlintBadgeSpec] = [:]
        var used: CGFloat = 0
        if let status, badges.indices.contains(status.index) {
            let full = badges[status.index]
            var forms = [full]
            if let short = status.short { forms.append(GlintBadgeSpec(text: short, symbol: full.symbol)) }
            if !locked, full.symbol != nil { forms.append(GlintBadgeSpec(text: "", symbol: full.symbol)) }
            let room = cell - min(nameWidth, statusNameRoom)
            if let form = forms.first(where: { width($0) + gap <= room }) ?? (locked ? nil : forms.last) {
                shown[status.index] = form
                used = width(form) + gap
            }
        }
        let room = cell - min(nameWidth, nameRoom)
        for i in order where badges.indices.contains(i) && i != status?.index {
            let need = width(badges[i]) + gap
            guard used + need <= room else { break }
            shown[i] = badges[i]
            used += need
        }
        return badges.indices.compactMap { shown[$0] }
    }
}

/// One related file in the resources table (system `Table` via `GlintReviewTable`).
nonisolated struct AppResourceRow: GlintReviewItem {
    let resource: AppResource
    nonisolated var name: String
    nonisolated var path: String
    nonisolated var sizeText: String
    nonisolated var sizeValue: Double
    nonisolated var dateText: String
    nonisolated var checked: Bool
    nonisolated var locked: Bool
    nonisolated var badges: [GlintBadgeSpec]
    /// The locked checkbox's tooltip: why this file cannot be chosen.
    nonisolated var lockedReason: String?
    nonisolated var id: LocationKey { resource.id }
}

extension AppResourceRow {
    /// Kind, confidence, then one status badge (locked reason > shared > admin), as they fit beside the name in a panel
    /// `panelWidth` wide (AppsBadgeFit: all of them beside a short name; else the status always, then the kind, then
    /// the confidence). `appLock`: why nothing of the app can be chosen (a system app, Glint itself), which outranks
    /// the file's own reason. `sizing`: the size walk is still running, so a file without a number is "계산 중"; after
    /// it, "크기 모름".
    /// `order`: which of the kind (0) and confidence (1) badges a narrow row keeps first. The related-files table
    /// passes [1, 0]: pre-checking there follows the confidence ("연관 높음"), and the path line already names the kind;
    /// the leftovers table keeps [0, 1], where pre-checking follows the kind (caches, logs).
    @MainActor static func make(_ r: AppResource, checked: Bool, locked: Bool, date: Date?,
                                appLock: String? = nil, sizing: Bool = false, panelWidth: CGFloat = 0,
                                order: [Int] = [0, 1]) -> AppResourceRow {
        var badges = [GlintBadgeSpec(text: AppsCopy.kindTitle(r.kind)), GlintBadgeSpec(text: AppsCopy.confidence(r.score), symbol: "link")]
        var status: AppsBadgeFit.Status? = AppsBadgeFit.Status(index: 2)
        if let refusal = r.refusal {
            badges.append(GlintBadgeSpec(text: AppsCopy.refusalBadge(refusal), symbol: "lock.fill"))
        } else if r.tccProtected {
            badges.append(GlintBadgeSpec(text: L("이름만", "Names only"), symbol: "eye.slash"))
        } else if r.location?.isReportOnly == true {
            badges.append(GlintBadgeSpec(text: L("보기만", "View only"), symbol: "eye"))
        } else if !r.sharedWith.isEmpty {
            badges.append(GlintBadgeSpec(text: L("다른 앱과 공유 \(r.sharedWith.count)개", "\(r.sharedWith.count) shared with other apps"), symbol: "person.2"))
            status?.short = L("공유 \(r.sharedWith.count)개", "\(r.sharedWith.count) shared")
        } else if r.needsAdmin {
            badges.append(GlintBadgeSpec(text: L("관리자 필요", "Admin required"), symbol: "lock.shield"))
        } else {
            status = nil
        }
        let sizeText: String = if r.tccProtected { "—" } else if let b = r.bytes { AppsCopy.bytes(b) }
            else { sizing ? L("계산 중", "Calculating") : AppsCopy.unknownSize }
        let name = AppsCopy.resourceName(r)
        let fitted = AppsBadgeFit.fit(badges, name: name, status: status, order: order, panelWidth: panelWidth,
                                      locked: locked)
        return AppResourceRow(resource: r, name: name, path: AppsCopy.tilde(r.id), sizeText: sizeText,
                              sizeValue: Double(r.bytes ?? -1), dateText: date.map(AppsCopy.date) ?? "—",
                              checked: checked, locked: locked, badges: fitted,
                              lockedReason: locked ? (appLock ?? AppsCopy.lockReason(r)) : nil)
    }
}

// MARK: - App resources

/// What a detail panel's body shows: the files are being found, none were found, or the table. The panel crossfades
/// when it changes (later size updates change the table's cells, not this).
enum AppsPanelContent: Hashable {
    case loading, empty, table
}

/// The highlighted app: header (icon, name, bundle id, version · architecture · vendor, "초기화" / "삭제"), the safety note, then its
/// related files with checkboxes (preselected per `isPreselected(mode: .uninstall)`; refused and name-only rows locked).
/// The table starts sorted by size, largest first (DESIGN.md §10.5).
struct AppsResourcePanel: View {
    let app: InstalledApp
    var onAction: (InstalledApp, UninstallMode) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @State private var tableSelection = Set<LocationKey>()
    @State private var sortOrder = [GlintReviewTable<AppResourceRow>.sizeComparator()]
    /// The panel's width (read, not animated): the header puts 초기화 / 삭제 under the name when narrow, and the table
    /// rows keep only the badges that leave the name its room.
    @State private var width: CGFloat = 0

    /// Below this the header's buttons drop under the name (the 900 pt minimum window), so the name, the bundle id and
    /// the two labelled buttons each keep their width.
    static let stackedHeaderWidth: CGFloat = 420

    var body: some View {
        let store = model.applications
        let resources = store.resourceList(for: app.id)
        let content: AppsPanelContent = !resources.isEmpty ? .table : store.loadingResources.contains(app.id) ? .loading : .empty
        VStack(alignment: .leading, spacing: 0) {
            header(store, resources: resources)
            ZStack {
                switch content {
                case .loading:
                    VStack(spacing: GlintTheme.Space.s) {
                        ProgressView().controlSize(.small)
                        Text(L("관련 파일을 찾는 중", "Finding related files")).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                case .empty:
                    AppsEmptyNote(L("관련 파일을 찾지 못했어요.", "No related files found."), symbol: "tray")
                        .transition(.opacity)
                case .table:
                    table(store, resources: resources)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(AppsMotion.swap, value: content)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clipShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.panel, style: .continuous))
        .glintPanel()
        .onChange(of: app.id) { _, _ in tableSelection = [] }
    }

    private func table(_ store: ApplicationsStore, resources: [AppResource]) -> some View {
        let selectable = store.canSelect(app)
        let appLock = selectable ? nil : AppsCopy.appLockReason(app.removability)
        let sizing = store.loadingResources.contains(app.id)
        let rows = resources.map { r in
            AppResourceRow.make(r, checked: selectable && store.isChecked(r, appID: app.id),
                                locked: !selectable || store.isLocked(r), date: store.modifiedDate(of: r, app: app),
                                appLock: appLock, sizing: sizing, panelWidth: width, order: [1, 0])
        }
        return GlintReviewTable(items: rows, selection: $tableSelection, sortOrder: $sortOrder) { row in
            store.toggle(row.resource, of: app)
        }
        .contextMenu(forSelectionType: LocationKey.self) { ids in
            let urls = resources.filter { ids.contains($0.id) }.map(\.url)
            if !urls.isEmpty {
                Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { Task { await store.revealInFinder(urls) } }
            }
        }
    }

    private func header(_ store: ApplicationsStore, resources: [AppResource]) -> some View {
        let selectable = store.canSelect(app)
        let summary = store.checkedResourceSummary(for: app.id)
        let stacked = width > 0 && width < Self.stackedHeaderWidth
        return VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
            HStack(alignment: .top, spacing: GlintTheme.Space.m) {
                AppsAppIcon(app: app, size: AppsMetrics.iconHeader)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(GlintTheme.Typography.title).foregroundStyle(p.textPrimary).lineLimit(1)
                    Text(app.bundleID ?? AppsCopy.tilde(app.url.path(percentEncoded: false)))
                        .font(GlintTheme.Typography.path)
                        .foregroundStyle(p.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Text(AppsCopy.detailLine(app))
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                }
                // The name block before the buttons: it truncates last, never the buttons' labels.
                .layoutPriority(1)
                Spacer(minLength: GlintTheme.Space.s)
                if selectable, !stacked { actions }
            }
            if selectable, stacked {
                // Narrow panel: under the name, aligned with it, so neither the name nor a label is cut.
                actions.padding(.leading, AppsMetrics.iconHeader + GlintTheme.Space.m)
            }
            HStack(spacing: 4) {
                ForEach(AppListRow.badges(app, store: store), id: \.self) { GlintBadge(text: $0.text, symbol: $0.symbol) }
                if selectable, !resources.isEmpty {
                    Text(L("관련 파일 \(AppsCopy.count(resources.count))개 중 \(AppsCopy.count(summary.count))개 선택 · \(AppsCopy.bytes(summary.bytes))", "\(AppsCopy.count(summary.count)) of \(AppsCopy.count(resources.count)) related files selected · \(AppsCopy.bytes(summary.bytes))"))
                        .font(GlintTheme.Typography.callout)
                        .foregroundStyle(p.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .appsRollingCount(summary.count, reduceMotion: a.reduceMotion)
                        .animation(AppsMotion.count(reduceMotion: a.reduceMotion), value: summary.bytes)
                }
            }
            note(store, resources: resources)
        }
        .padding(.horizontal, GlintTheme.Space.panelPadding)
        .padding(.top, GlintTheme.Space.l)
        .padding(.bottom, GlintTheme.Space.m)
    }

    /// "초기화" and "삭제": always at their own width (a squeezed inline button lost its label, an empty capsule).
    private var actions: some View {
        HStack(spacing: GlintTheme.Space.m) {
            Button(L("초기화", "Reset")) { onAction(app, .reset) }
                .buttonStyle(GlintInlineButtonStyle())
                .accessibilityLabel(L("\(app.name) 초기화", "Reset \(app.name)"))
                .help(L("앱은 남기고 설정과 데이터만 휴지통으로 옮겨요", "Keep the app and move only settings and data to Trash"))
            Button(L("삭제", "Remove")) { onAction(app, .uninstall) }
                .buttonStyle(GlintInlineButtonStyle())
                .accessibilityLabel(L("\(app.name) 삭제", "Remove \(app.name)"))
                .help(L("앱과 고른 관련 파일을 휴지통으로 옮겨요", "Move the app and selected files to Trash"))
        }
        .fixedSize()
    }

    /// The safety note under the header. Ink follows the symbol (§3.1, §8): warningText only with `hand.raised.fill`
    /// (the missing Full Disk Access, drawn as on the idle panel and in Settings: the user has to act), the protected
    /// system app's `lock.fill` in neutral ink like every other lock (semibold for weight, never amber).
    @ViewBuilder private func note(_ store: ApplicationsStore, resources: [AppResource]) -> some View {
        let (symbol, text, weight, ink): (String, String, Font.Weight, Color) = switch app.removability {
        case .system:
            ("lock.fill", L("macOS가 보호하는 시스템 앱이에요. 지우거나 초기화하지 않고, 관련 파일도 건드리지 않아요.", "macOS protects this app. Removal, reset and related file cleanup are disabled."), .semibold, p.textSecondary)
        case .glintItself: ("info.circle", L("Glint 자신이에요. 여기서는 지우지 않아요.", "Glint cannot remove itself here."), .regular, p.textSecondary)
        case .needsAdmin: ("lock.shield", L("관리자 소유 앱이에요. 지울 때 Finder가 관리자 암호를 물어요.", "Admin-owned app. Finder will request an administrator password."), .regular, p.textSecondary)
        case .removable:
            resources.contains(where: \.tccProtected)
                ? ("hand.raised.fill", L("전체 디스크 접근 권한이 없어 컨테이너는 이름만 보여요. 지울 수 없어요.", "Without Full Disk Access only container names are visible. Removal unavailable."), .semibold, p.warningText)
                : ("link", L("연관이 ‘높음’이고 다른 앱과 함께 쓰지 않는 파일만 미리 골랐어요. 나머지는 직접 골라 주세요.", "Only unshared, high-confidence matches are preselected. Review the rest manually."), .regular,
                   p.textSecondary)
        }
        Label(text, systemImage: symbol)
            .font(GlintTheme.Typography.callout.weight(weight))
            .foregroundStyle(ink)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Leftover group

/// The highlighted leftover group: owner, strength and why, then its files (only regenerable kinds preselected),
/// sorted by size, largest first (DESIGN.md §10.5).
struct AppsLeftoverPanel: View {
    let group: LeftoverGroup
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @State private var tableSelection = Set<LocationKey>()
    @State private var sortOrder = [GlintReviewTable<AppResourceRow>.sizeComparator()]
    /// The panel's width (read, not animated): the rows keep only the badges that leave the name its room.
    @State private var width: CGFloat = 0

    var body: some View {
        let store = model.applications
        // The scan sized the groups before browsing began: a file still without a number was not measured.
        let rows = group.resources.map { r in
            AppResourceRow.make(r, checked: store.isChecked(r, leftover: group), locked: store.isLocked(r),
                                date: store.modifiedDate(of: r), panelWidth: width)
        }
        let selected = store.selectedBytes(of: group)
        let counts = store.leftoverCheckCounts(group)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
                HStack(alignment: .top, spacing: GlintTheme.Space.m) {
                    GlintIconWell(symbol: "folder.badge.questionmark", size: AppsMetrics.iconHeader)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.displayName).font(GlintTheme.Typography.title).foregroundStyle(p.textPrimary).lineLimit(1)
                        Text(group.id).font(GlintTheme.Typography.path).foregroundStyle(p.textTertiary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Text(AppsCopy.strengthDetail(group.strength))
                            .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 4) {
                    AppsStrengthBadge(strength: group.strength)
                    Text(L("파일 \(AppsCopy.count(group.resources.count))개 중 \(AppsCopy.count(counts.checked))개 선택 · \(AppsCopy.bytes(group.totalBytes)) 중 \(AppsCopy.bytes(selected))", "\(AppsCopy.count(counts.checked)) of \(AppsCopy.count(group.resources.count)) files selected · \(AppsCopy.bytes(selected)) of \(AppsCopy.bytes(group.totalBytes))"))
                        .font(GlintTheme.Typography.callout)
                        .foregroundStyle(p.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .appsRollingCount(counts.checked, reduceMotion: a.reduceMotion)
                        .animation(AppsMotion.count(reduceMotion: a.reduceMotion), value: selected)
                }
                Label(L("다시 만들어지는 캐시와 로그만 미리 골랐어요. 설정과 데이터는 직접 골라 주세요.", "Only regenerable caches and logs are preselected. Choose settings and data manually."), systemImage: "hand.raised.fill")
                    .font(GlintTheme.Typography.callout.weight(.semibold))
                    .foregroundStyle(p.warningText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, GlintTheme.Space.panelPadding)
            .padding(.top, GlintTheme.Space.l)
            .padding(.bottom, GlintTheme.Space.m)
            GlintReviewTable(items: rows, selection: $tableSelection, sortOrder: $sortOrder) { row in
                store.toggle(row.resource, leftover: group)
            }
            .contextMenu(forSelectionType: LocationKey.self) { ids in
                let urls = group.resources.filter { ids.contains($0.id) }.map(\.url)
                if !urls.isEmpty {
                    Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { Task { await store.revealInFinder(urls) } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clipShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.panel, style: .continuous))
        .glintPanel()
        .onChange(of: group.id) { _, _ in tableSelection = [] }
    }
}

// MARK: - Installers

/// One installer file in the installers table.
nonisolated struct AppInstallerRow: GlintReviewItem {
    let file: InstallerFile
    nonisolated var name: String
    nonisolated var path: String
    nonisolated var sizeText: String
    nonisolated var sizeValue: Double
    nonisolated var dateText: String
    nonisolated var checked: Bool
    nonisolated var locked: Bool
    nonisolated var badges: [GlintBadgeSpec]
    /// The locked checkbox's tooltip: why this file cannot be chosen.
    nonisolated var lockedReason: String?
    nonisolated var id: LocationKey { file.id }
}

/// 설치 파일: one table across the middle and the right. Nothing is preselected and there is no select-all; each
/// file is checked by hand and moved to the Trash after the sheet. Delete in the focused table opens that sheet for
/// the checked files, as in the app and leftover lists. The table's row selection lives in the store, so the
/// toolbar's "Finder에서 보기" reveals it.
struct AppsInstallersPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @Environment(\.appsGroupsInMenu) private var groupsInMenu
    @GlintA11yState private var a
    @State private var sortOrder: [KeyPathComparator<AppInstallerRow>] = [GlintReviewTable<AppInstallerRow>.sizeComparator()]
    /// The panel's width (read, not animated): the rows keep only the badges that leave the name its room.
    @State private var width: CGFloat = 0

    var body: some View {
        @Bindable var store = model.applications
        let files = store.visibleInstallers
        let rows = files.map { row($0, store: store) }
        let selectedCount = store.checkedInstallers.count
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if groupsInMenu {
                        AppsGroupMenu(font: GlintTheme.Typography.title)
                    } else {
                        Text(L("설치 파일", "Installers")).font(GlintTheme.Typography.title).foregroundStyle(p.textPrimary)
                    }
                    Text(selectedCount > 0
                         ? L("\(AppsCopy.bytes(store.installersBytes)) 중 \(AppsCopy.bytes(store.selectedInstallerBytes)) · \(AppsCopy.count(store.installers.count))개 중 \(AppsCopy.count(selectedCount))개", "\(AppsCopy.bytes(store.selectedInstallerBytes)) of \(AppsCopy.bytes(store.installersBytes)) · \(AppsCopy.count(selectedCount)) of \(AppsCopy.count(store.installers.count))")
                         : L("\(AppsCopy.bytes(store.installersBytes)) · 파일 \(AppsCopy.count(store.installers.count))개", "\(AppsCopy.bytes(store.installersBytes)) · \(AppsCopy.count(store.installers.count)) files"))
                        .font(GlintTheme.Typography.body)
                        .foregroundStyle(p.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .appsRollingCount(selectedCount, reduceMotion: a.reduceMotion)
                        .animation(AppsMotion.count(reduceMotion: a.reduceMotion), value: store.selectedInstallerBytes)
                    Spacer(minLength: 0)
                }
                // Names exactly the kinds the list holds (an archive is neither a disk image nor a package).
                Text(AppsCopy.installersDescription(Set(store.installers.map(\.kind))))
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                Label(L("다운로드한 파일이라 자동으로 고르지 않아요. 필요 없는 것만 직접 골라 주세요.", "Downloads are never preselected. Choose only files you no longer need."), systemImage: "hand.raised.fill")
                    .font(GlintTheme.Typography.callout.weight(.semibold))
                    .foregroundStyle(p.warningText)
                    .lineLimit(1)
            }
            .padding(.horizontal, GlintTheme.Space.panelPadding)
            .padding(.top, GlintTheme.Space.l)
            .padding(.bottom, GlintTheme.Space.m)
            ZStack {
                if rows.isEmpty {
                    Group {
                        if store.isSearching {
                            AppsEmptyNote.searchMiss(store.searchText, L("설치 파일", "Installers"))
                        } else if store.catalogFailed {
                            // The scan stopped at the failed catalog: nobody looked, so never "none left".
                            AppsEmptyNote(L("설치 파일을 확인하지 못했어요.", "Couldn’t check installers."), symbol: "exclamationmark.circle")
                        } else {
                            AppsEmptyNote(L("남아 있는 설치 파일이 없어요.", "No remaining installers."), symbol: "checkmark.circle")
                        }
                    }
                    .transition(.opacity)
                } else {
                    GlintReviewTable(items: rows, selection: $store.selectedInstallerRowIDs, sortOrder: $sortOrder) { row in
                        store.toggle(row.file)
                    }
                    .contextMenu(forSelectionType: LocationKey.self) { ids in
                        let urls = files.filter { ids.contains($0.id) }.map(\.url)
                        if !urls.isEmpty {
                            Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { Task { await store.revealInFinder(urls) } }
                        }
                    }
                    .onDeleteCommand { store.requestDeleteFromKeyboard() }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(AppsMotion.swap, value: rows.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clipShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.panel, style: .continuous))
        .glintPanel()
    }

    private func row(_ f: InstallerFile, store: ApplicationsStore) -> AppInstallerRow {
        var badges = [GlintBadgeSpec(text: AppsCopy.installerKind(f.kind))]
        // The status (refused, mounted) always, then the matching app, then the kind (the extension already says it).
        var order = [0]
        if let app = f.matchingAppName {
            badges.append(GlintBadgeSpec(text: L("\(app) 이름 일치", "Matches \(app)"), symbol: "checkmark.circle"))
            order.insert(badges.count - 1, at: 0)
        }
        var status: AppsBadgeFit.Status?
        if let refusal = f.refusal {
            badges.append(GlintBadgeSpec(text: AppsCopy.refusalBadge(refusal), symbol: "lock.fill"))
            status = AppsBadgeFit.Status(index: badges.count - 1)
        } else if f.isMounted {
            badges.append(GlintBadgeSpec(text: L("열려 있음", "Open"), symbol: "externaldrive"))
            status = AppsBadgeFit.Status(index: badges.count - 1)
        }
        let locked = f.candidate == nil || f.refusal != nil
        let name = f.url.lastPathComponent
        return AppInstallerRow(file: f, name: name, path: AppsCopy.tilde(f.url.path(percentEncoded: false)),
                               sizeText: AppsCopy.bytes(f.bytes), sizeValue: Double(f.bytes),
                               dateText: f.candidate?.newestModification.map(AppsCopy.date) ?? "—",
                               checked: store.checkedInstallers.contains(f.id), locked: locked,
                               badges: AppsBadgeFit.fit(badges, name: name, status: status, order: order,
                                                        panelWidth: width, locked: locked),
                               lockedReason: locked ? AppsCopy.lockReason(f) : nil)
    }
}
