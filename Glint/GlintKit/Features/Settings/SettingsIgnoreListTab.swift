import GlintCore
import SwiftUI

/// Settings › 무시 목록: every rule the scans and disposals honour, newest first, with the module it came from, the
/// date it was added and whether its target still exists. Removing a rule never touches a file. When the list cannot
/// be read the store fails closed and this tab offers the one way out (초기화). A click anywhere on a row selects it
/// (keyboard: Tab to the row, Space; ⌘A selects every visible rule, Delete removes the selection: the remove button
/// carries the key, so it works without keyboard focus in the list too); the actions stay pinned under the list so they
/// never scroll away.
struct SettingsIgnoreListTab: View {
    enum Confirm: Identifiable {
        case clear(Module)
        case reset(path: String?)
        var id: String {
            switch self {
            case .clear(let m): "clear.\(m.rawValue)"
            case .reset: "reset"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @State private var selection: Set<UUID> = []
    @State private var confirm: Confirm?

    var body: some View {
        @Bindable var store = model.ignoreList
        let visible = store.visibleRules
        let quick: Animation? = a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick)
        Form {
            if let error = store.unavailable {
                Section {
                    SettingsIgnoreUnavailableBanner(error: error) { confirm = .reset(path: Self.path(of: error)) }
                }
                .transition(.opacity)
            }

            Section {
                Picker(L("보기", "View"), selection: $store.filterModule) {
                    Text(L("전체 · \(RecordText.count(store.rules.count))개", "All · \(RecordText.count(store.rules.count))")).tag(Module?.none)
                    ForEach(store.modulesWithRules) { module in
                        Text(L("\(module.plainTitle) · \(RecordText.count(store.count(from: module)))개", "\(module.plainTitle) · \(RecordText.count(store.count(from: module)))")).tag(Optional(module))
                    }
                }
                .disabled(store.rules.isEmpty)
            }

            Section {
                if visible.isEmpty {
                    SettingsIgnoreEmptyRow(unavailable: store.unavailable != nil)
                } else {
                    ForEach(visible) { rule in
                        SettingsIgnoreRuleRow(rule: rule, title: store.title(rule), subtitle: subtitle(rule, store),
                                              isMissing: store.missing.contains(rule.id),
                                              isSelected: selectionBinding(rule.id))
                    }
                }
            } header: {
                Text(store.filterModule.map { L("\($0.plainTitle)에서 추가한 규칙 \(RecordText.count(visible.count))개", "\(RecordText.count(visible.count)) rules from \($0.plainTitle)") }
                     ?? L("규칙 \(RecordText.count(visible.count))개", "\(RecordText.count(visible.count)) rules"))
                    .contentTransition(a.reduceMotion ? .opacity : .numericText())
                    .animation(quick, value: visible.count)
            } footer: {
                Text(L("규칙을 지우면 그 항목이 다음 스캔부터 다시 결과에 나타나요. 파일은 지우지 않아요.", "Removing a rule returns the item to future scans. No files are deleted."))
            }
            // A filter change or a removal moves the rows instead of swapping the list in one frame.
            .animation(quick, value: visible.map(\.id))
        }
        .formStyle(.grouped)
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: store.unavailable != nil)
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar(store, visible: visible) }
        .onDeleteCommand { removeSelected(store) }
        .task { await store.load() }
        .onChange(of: store.rules) { _, rules in selection.formIntersection(Set(rules.map(\.id))) }
        .onChange(of: store.filterModule) { _, _ in selection.formIntersection(Set(store.visibleRules.map(\.id))) }
        .sheet(item: $confirm) { item in confirmSheet(item, store) }
    }

    /// Pinned under the list (system window background, no glass): select all, remove the selection, clear a module.
    private func actionBar(_ store: IgnoreListStore, visible: [IgnoreRule]) -> some View {
        let locked = store.unavailable != nil
        let visibleIDs = Set(visible.map(\.id))
        return VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: GlintTheme.Space.s) {
                Button(L("모두 선택", "Select All")) { selection.formUnion(visibleIDs) }
                    .keyboardShortcut("a", modifiers: .command)
                    .disabled(visible.isEmpty || locked || visibleIDs.isSubset(of: selection))
                Button {
                    removeSelected(store)
                } label: {
                    Text(selection.isEmpty ? L("선택한 규칙 지우기", "Remove selected rules") : L("선택한 규칙 \(RecordText.count(selection.count))개 지우기", "Remove \(RecordText.count(selection.count)) selected rules"))
                        .contentTransition(a.reduceMotion ? .opacity : .numericText())
                }
                // Delete (⌫) answers here as well as through onDeleteCommand, which needs focus inside the Form: a
                // pointer user who clicked rows has none. The tab has no text field, so the key is free.
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(selection.isEmpty || locked)
                Spacer()
                clearAllControl(store)
            }
            .padding(.horizontal, GlintTheme.Space.xl)
            .padding(.vertical, 10)
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: selection.count)
            if let error = store.actionError {
                Label {
                    Text(L("바꾸지 못했어요 · \(RecordText.failure(error))", "Change failed · \(RecordText.failure(error))")).foregroundStyle(p.textPrimary)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(p.dangerText)
                }
                .font(GlintTheme.Typography.body)
                .padding(.horizontal, GlintTheme.Space.xl)
                .padding(.bottom, 10)
                .transition(.opacity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: store.actionError != nil)
    }

    private func removeSelected(_ store: IgnoreListStore) {
        guard !selection.isEmpty, store.unavailable == nil else { return }
        let ids = selection
        selection = []
        Task { await store.remove(ids) }
    }

    @ViewBuilder private func clearAllControl(_ store: IgnoreListStore) -> some View {
        if let module = store.filterModule {
            Button(L("\(module.plainTitle) 규칙 모두 지우기…", "Clear all \(module.plainTitle) rules…")) { confirm = .clear(module) }
                .disabled(store.count(from: module) == 0 || store.unavailable != nil)
        } else {
            Menu(L("모듈별로 모두 지우기", "Clear by section")) {
                ForEach(store.modulesWithRules) { module in
                    Button(L("\(module.plainTitle)에서 추가한 규칙 \(RecordText.count(store.count(from: module)))개…", "\(RecordText.count(store.count(from: module))) rules from \(module.plainTitle)…")) {
                        confirm = .clear(module)
                    }
                }
            }
            .fixedSize()
            .disabled(store.rules.isEmpty || store.unavailable != nil)
        }
    }

    @ViewBuilder private func confirmSheet(_ item: Confirm, _ store: IgnoreListStore) -> some View {
        switch item {
        case .clear(let module):
            let rules = store.rules(from: module)
            let n = RecordText.count(rules.count)
            GlintConfirmSheet(title: L("\(module.plainTitle)에서 추가한 규칙을 모두 지울까요?", "Remove all rules added from \(module.plainTitle)?"),
                              message: L("규칙 \(n)개를 지워요. 이 항목들은 다음 스캔부터 다시 결과에 나타나요. 파일은 지우지 않아요.", "Remove \(n) rules. Items return to future scans. No files are deleted."),
                              confirmTitle: L("규칙 \(n)개 지우기", "Remove \(n) rules"),
                              cancel: { confirm = nil },
                              confirm: {
                                  confirm = nil
                                  selection.subtract(rules.map(\.id))
                                  Task { await store.removeAll(from: module) }
                              }) {
                ForEach(Array(rules.prefix(5).enumerated()), id: \.element.id) { index, rule in
                    if index > 0 { GlintHairline(leadingInset: SettingsConfirmRuleLine.inset) }
                    SettingsConfirmRuleLine(title: store.title(rule), subtitle: subtitle(rule, store))
                }
                if rules.count > 5 {
                    GlintHairline(leadingInset: SettingsConfirmRuleLine.inset)
                    SettingsConfirmRuleLine(title: L("외 \(RecordText.count(rules.count - 5))개", "and \(RecordText.count(rules.count - 5)) more"), subtitle: nil)
                }
            }
        case .reset(let path):
            GlintConfirmSheet(title: L("무시 목록을 초기화할까요?", "Reset the Ignore List?"),
                              message: L("빈 목록으로 다시 시작해요. 읽지 못한 파일은 지우지 않고 옆에 따로 보관해요. 그동안 제외했던 항목은 다음 스캔부터 다시 결과에 나타나요.", "Start with an empty list. Keep the unreadable file alongside it. Previously ignored items return on the next scan."),
                              confirmTitle: L("초기화", "Reset"),
                              cancel: { confirm = nil },
                              confirm: {
                                  confirm = nil
                                  selection = []
                                  Task { await store.reset() }
                              }) {
                SettingsConfirmRuleLine(title: L("읽지 못한 무시 목록 파일", "Unreadable Ignore List"),
                                        subtitle: path.map(RecordText.abbreviated) ?? "ignore-list.json")
            }
        }
    }

    private func subtitle(_ rule: IgnoreRule, _ store: IgnoreListStore) -> String {
        let base: String = switch rule.target {
        case .path(let path): RecordText.abbreviated(path)
        default: store.kindText(rule)
        }
        return base
    }

    private func selectionBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { selection.contains(id) },
                set: { on in if on { selection.insert(id) } else { selection.remove(id) } })
    }

    static func path(of error: GlintError) -> String? {
        if case .ignoreListUnavailable(let path) = error { return path }
        return nil
    }
}

/// One rule: selection checkbox, kind glyph, name + full path (head truncation), note, module and missing-target badges,
/// the date it was added (absolute + relative). The whole row is the toggle: one row button (GlintRowButtonStyle on an
/// opaque surface: hover wash, press, selected accentSoft, the row's focus ring) that is the row's one keyboard stop and
/// VoiceOver element (toggle trait, the whole rule as its label, 선택됨 / 선택 안 됨 as its value); the checkbox inside
/// is a picture (GlintCheckboxPicture), never a second button.
struct SettingsIgnoreRuleRow: View {
    let rule: IgnoreRule
    let title: String
    let subtitle: String
    let isMissing: Bool
    @Binding var isSelected: Bool
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        Button { isSelected.toggle() } label: { content }
            .buttonStyle(GlintRowButtonStyle(isSelected: isSelected, opaqueSurface: true))
            // The row's fill and its icon well are concentric with the shape around them (ConcentricRectangle); a Form
            // cell offers none, so both came out square. A row-radius shape here: the fill resolves to 9, the well to
            // its own 8 (as the menu bar window's wells, MenuBarScreen).
            .containerShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.row, style: .continuous))
            .accessibilityLabel(accessibilityText)
            .accessibilityValue(isSelected ? L("선택됨", "Selected") : L("선택 안 됨", "Not selected"))
            .accessibilityAddTraits(.isToggle)
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: isSelected)
    }

    private var content: some View {
        HStack(spacing: 10) {
            GlintCheckboxPicture(state: isSelected ? .on : .off)
            GlintIconWell(symbol: symbol, size: GlintTheme.Size.iconWellRow, tint: p.textSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                if let note = rule.note, !note.isEmpty {
                    Text(L("메모 · \(note)", "Note · \(note)"))
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: GlintTheme.Space.s)
            VStack(alignment: .trailing, spacing: GlintTheme.Space.xs) {
                HStack(spacing: GlintTheme.Space.xs) {
                    if isMissing { GlintBadge(text: L("대상 없음", "No target"), symbol: "questionmark.folder") }
                    GlintBadge(text: rule.addedFrom.plainTitle, symbol: rule.addedFrom.symbol)
                }
                Text(RecordText.dayAndRelative(rule.addedAt))
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
                    // Whole on one line ("2026. 10. 20. · 14일 전"); the path beside it truncates at its head instead.
                    .fixedSize()
            }
        }
        .padding(.horizontal, GlintTheme.Space.s)
        .padding(.vertical, 6)
    }

    /// The row's VoiceOver label: the whole rule (the toggle trait and the value say whether it is selected).
    private var accessibilityText: String {
        var parts = [title, subtitle]
        if let note = rule.note, !note.isEmpty { parts.append(L("메모 \(note)", "Note \(note)")) }
        parts.append(L("\(rule.addedFrom.plainTitle)에서 추가", "Added from \(rule.addedFrom.plainTitle)"))
        parts.append(RecordText.dayAndRelative(rule.addedAt))
        if isMissing { parts.append(L("대상 없음", "No target")) }
        return parts.joined(separator: ", ")
    }

    private var symbol: String {
        switch rule.target {
        case .path: "folder"
        case .bundleID: "app"
        case .category: "square.stack.3d.up"
        case .namePattern: "textformat"
        }
    }
}

/// The list's empty state (GlintEmptyState): what the list is for and how a rule gets here, or, when the list could not
/// be read, that 초기화 above is the way back.
struct SettingsIgnoreEmptyRow: View {
    let unavailable: Bool

    var body: some View {
        Group {
            if unavailable {
                GlintEmptyState(symbol: "exclamationmark.circle", title: L("규칙을 보여 줄 수 없어요", "Rules unavailable"),
                                detail: L("목록을 초기화하면 다시 규칙을 더할 수 있어요.", "Reset the list to add rules again."))
            } else {
                GlintEmptyState(symbol: "eye.slash", title: L("무시 목록이 비어 있어요", "Ignore List is empty"),
                                detail: L("검토 화면에서 항목을 고르고 \"무시 목록에 추가\"를 누르면 여기에 모여요. 무시한 항목은 스캔 결과에도, 정리에도 나오지 않아요.", "Select items during review and choose Add to Ignore List. Ignored items stay out of scan results and cleanup."))
            }
        }
        // Its symbol well keeps its own rounded corners inside the Form cell (see SettingsIgnoreRuleRow).
        .containerShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.row, style: .continuous))
    }
}

/// Fail-closed banner (the ignore list could not be read): failure shape + words, the file, and 초기화.
struct SettingsIgnoreUnavailableBanner: View {
    let error: GlintError
    var onReset: () -> Void
    @Environment(\.glintPalette) private var p

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(p.dangerText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(L("무시 목록을 읽지 못했어요", "Can’t read Ignore List"))
                    .font(GlintTheme.Typography.headline)
                    .foregroundStyle(p.textPrimary)
                Text(L("제외한 항목까지 지우지 않도록 정리와 삭제를 멈춰 두었어요. 초기화하면 빈 목록으로 다시 시작해요.", "Cleanup is paused to protect exclusions. Reset to begin with an empty list."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
                if let path = SettingsIgnoreListTab.path(of: error) {
                    Text(RecordText.abbreviated(path))
                        .font(GlintTheme.Typography.path)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            Button(L("초기화…", "Reset…"), action: onReset)
        }
        .padding(.vertical, 4)
        .listRowBackground(p.dangerSoft)
        .accessibilityElement(children: .contain)
    }
}

/// A rule line inside a confirmation sheet's well.
struct SettingsConfirmRuleLine: View {
    /// Where the text starts; the separators between lines start there too.
    static let inset: CGFloat = 14

    let title: String
    let subtitle: String?
    @Environment(\.glintPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary).lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 9)
    }
}
