// GlintFeatures · AppsParts: small views the 앱 screens share (app icon, danger row surface, the empty note, the
// stage-list panel, the panel-header sort menu, the done screen's audit panel) and the list keyboard. Wells,
// hairlines, row captions, tile hints and empty states are the design system's; what is left here has no shared
// equivalent yet (requests filed, never added to GlintDesign.swift from here).
import AppKit
import GlintCore
import SwiftUI

/// The app's Finder icon, or, when the bundle is not on this disk, an `app.dashed` glyph in a sunken well (the generic
/// application bitmap rendered as a blank grey square and read as broken). Below the row well (the 22 pt done-row icon,
/// no GlintIconWell class) the dashed outline stands alone, as large as an icon's artwork: a well that small would hold
/// a glyph too big for it.
struct AppsAppIcon: View {
    let app: InstalledApp
    var size: CGFloat = GlintTheme.Size.iconWellRow
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        Group {
            if let image = model.applications.icon(for: app) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
            } else if size < GlintTheme.Size.iconWellRow {
                Image(systemName: "app.dashed")
                    .font(GlintTheme.Typography.glyphStatus)
                    .foregroundStyle(p.textSecondary)
                    .frame(width: size, height: size)
            } else {
                GlintIconWell(symbol: "app.dashed", size: size, tint: p.textSecondary)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A note inside a list or a detail column: the design system's compact empty state, with its own inset (no second
/// one here, so the note sits where every module's compact empty state does). The symbol says what kind of empty it
/// is (§8): `hand.point.left` for "choose on the left", `magnifyingglass` for a search miss, `tray` for nothing found,
/// `checkmark.circle` only for nothing left to do.
struct AppsEmptyNote: View {
    let title: String
    let symbol: String

    init(_ title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }

    /// The search found nothing of `what` in this list.
    static func searchMiss(_ query: String, _ what: String) -> AppsEmptyNote {
        AppsEmptyNote(L("‘\(query.trimmingCharacters(in: .whitespaces))’와 맞는 \(what)이 없어요.", "No \(what) match “\(query.trimmingCharacters(in: .whitespaces))”."), symbol: "magnifyingglass")
    }

    var body: some View {
        GlintEmptyState(symbol: symbol, title: title, compact: true)
    }
}

extension View {
    /// The panel around a list of ScanStageRows (the scanning and the removing screen): the panel padding at the sides
    /// (Space.panelPadding, §6), one small inset above the first row and below the last (the rows carry their own
    /// 40 pt height). The spacing above the panel belongs to the screen. Request filed: one shared stage-list container
    /// in the design system, so every module's lists sit alike.
    func appsStageListPanel() -> some View {
        padding(.horizontal, GlintTheme.Space.panelPadding)
            .padding(.vertical, GlintTheme.Space.xs)
            .glintPanel()
    }
}

/// A panel header's sort control (DESIGN.md §4.7, §11: the header's sort `Menu`): a menu in the inline-button look of
/// the header's other controls, with its own chevron so it reads as a menu whichever way the system draws the
/// indicator. The same form as the 정리 review header (request filed: one shared sort menu in the design system).
struct AppsSortMenu<Key: Hashable>: View {
    @Binding var selection: Key
    let options: [(key: Key, title: String)]

    var body: some View {
        let current = options.first { $0.key == selection }?.title ?? ""
        Menu {
            Picker(L("정렬", "Sort"), selection: $selection) {
                ForEach(options.indices, id: \.self) { i in Text(options[i].title).tag(options[i].key) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(current)
                Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .buttonStyle(GlintInlineButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L("정렬", "Sort"))
        .accessibilityValue(current)
    }
}

/// "감사 기록" under the done screen's next steps (DESIGN.md §10.11): the deletion log every removal of the session was
/// written to (the shared engine's log, the same file every module's runs write), its path, and a Finder button
/// beside the title. Request filed: one GlintAuditPanel(path:reveal:) in the design system for every done screen.
struct AppsAuditPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.applications
        VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
            HStack(alignment: .center, spacing: GlintTheme.Space.s) {
                Text(L("감사 기록", "Audit log")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: GlintTheme.Space.s)
                Button {
                    Task { await store.revealDeletionLog() }
                } label: {
                    Label(L("Finder에서 보기", "Show in Finder"), systemImage: "folder")
                }
                .buttonStyle(GlintInlineButtonStyle())
                .accessibilityLabel(L("감사 기록을 Finder에서 보기", "Show audit log in Finder"))
            }
            Text(L("옮긴 항목마다 한 줄씩 남겨요.", "Each moved item has its own entry."))
                .font(GlintTheme.Typography.caption)
                .foregroundStyle(p.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(AppsCopy.tilde(store.deletionLogURL.path(percentEncoded: false)))
                .font(GlintTheme.Typography.path)
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
                .truncationMode(.head)
                .textSelection(.enabled)
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}

// MARK: - List keyboard (app list, 잔여 파일)

/// Keyboard state of a list panel: whether a key the list handled put the highlight where it is, so the accentEdge
/// ring marks the row the keys act on once the keyboard is in use, and neither a click nor focus arriving on its own
/// (the window's first key view at appear) draws it; the highlighted row's accentSoft shows the row meanwhile, as a
/// table's selection does.
///
/// "The keys act on the list" is read from the window, not from SwiftUI focus alone: with the Mac's keyboard
/// navigation off (the default) the list's focus stop is never granted SwiftUI focus (`focus` stays nil, captured
/// 2026-11-03), yet the window's SwiftUI content holds the first responder and its keys reach the list. They stop
/// reaching it once an AppKit table, outline or text field (the detail's file table, the sidebar, the search field)
/// takes the first responder: `keysReachList` follows that (AppsKeyResponderReader).
///
/// A reference the panel holds in its @State: the key handlers, the first-responder reader and the rows' click all
/// change this one object. As a value written back through a binding, a key handler's write once put back a stale
/// copy of `keysReachList` (captured 2026-11-03 in the leftover list) and the ring never showed.
@MainActor @Observable
final class AppsListKeys {
    var keyboardDriven = false
    /// The window's first responder is its SwiftUI content (no table, outline or text field has the keys).
    var keysReachList = true

    /// A row click: the list takes keyboard focus (↑ ↓ / Space / Delete act from the clicked row on), without the ring.
    func clicked(focus: FocusState<ApplicationsStore.SelectionKind?>.Binding, list: ApplicationsStore.SelectionKind) {
        keyboardDriven = false
        focus.wrappedValue = list
    }

    /// The ring on the highlighted row: a key the list handled moved or toggled it, the keys still reach the list
    /// (SwiftUI focus on it, or on nothing while the content holds the first responder), and the window is active.
    func showsRing(focus: ApplicationsStore.SelectionKind?, list: ApplicationsStore.SelectionKind, windowActive: Bool) -> Bool {
        keyboardDriven && keysReachList && windowActive && (focus == list || focus == nil)
    }
}

/// Reports whether its window's first responder is the window's SwiftUI content, i.e. not an AppKit table or outline
/// (the detail's file table, the sidebar) and not a text field's editor (the toolbar search), observed with KVO on
/// `NSWindow.firstResponder`. Draws nothing and takes no clicks.
struct AppsKeyResponderReader: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) { view.onChange = onChange }

    static func keysReachContent(_ responder: NSResponder?) -> Bool {
        guard let responder, responder is NSView else { return false }
        return !(responder is NSTableView || responder is NSText)
    }

    final class ReaderView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?
        private var last: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // AppKit changes the first responder on the main thread, where KVO calls back.
            observation = window?.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    let reach = AppsKeyResponderReader.keysReachContent(window.firstResponder)
                    // Outside SwiftUI's update (the initial call lands while the view moves into the window).
                    Task { @MainActor in self?.report(reach) }
                }
            }
        }

        private func report(_ reach: Bool) {
            guard reach != last else { return }
            last = reach
            onChange?(reach)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The list as one focus stop, like a table: ↑ ↓ move the highlight (scrolled into view), Space toggles the
/// highlighted row's checkbox, Delete opens the confirmation sheet for what the bar's primary would remove (or, with
/// nothing checked in the app list, the highlighted app). Every removal still goes through the sheet.
///
/// Focus belongs to the browse screen (one FocusState for both lists), and the modifier sits on a container that
/// outlives the rows: another group swaps the rows inside it, so the keys keep working; another list kind replaces
/// the list, and `restore` hands it the focus the old list had.
///
/// The focus stop is a key catcher behind the rows, not the container around them:
/// - It is no ancestor of the rows, so a row button's own focus look (which follows the nearest focusable ancestor)
///   never rings every row whenever the list holds SwiftUI focus. The ring marks only the row the keys act on.
/// - Asking for it (a row click, a key) also takes the window's first responder back from a table or the sidebar, so
///   the keys come to the list even where SwiftUI grants it no focus (keyboard navigation off, AppsListKeys).
/// A key that reaches the list while a row or checkbox inside it holds focus (keyboard navigation on) takes the focus
/// back to the list first, so the ring follows the keys there too.
private struct AppsListKeyboard: ViewModifier {
    let keys: AppsListKeys
    var focus: FocusState<ApplicationsStore.SelectionKind?>.Binding
    let list: ApplicationsStore.SelectionKind
    @Binding var restore: ApplicationsStore.SelectionKind?
    let store: ApplicationsStore
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear
                    .focusable(interactions: .edit)
                    .focused(focus, equals: list)
                    .focusEffectDisabled()
                    .accessibilityHidden(true)
            }
            .background {
                AppsKeyResponderReader { reach in
                    keys.keysReachList = reach
                    // The keys left for a table, the sidebar or the search field: the ring waits for the next key the
                    // list handles.
                    if !reach { keys.keyboardDriven = false }
                }
                .accessibilityHidden(true)
            }
            .onChange(of: focus.wrappedValue) { old, new in
                // Focus moved from the list to another SwiftUI stop.
                if old == list, new != list { keys.keyboardDriven = false }
            }
            // On appearing, or when the hand-off is asked for just after (either order within the kind switch).
            .onChange(of: restore, initial: true) { _, wanted in
                guard wanted == list else { return }
                restore = nil
                // The next turn of the run loop: the new list is in the window by then, so it can take first responder.
                Task { focus.wrappedValue = list }
            }
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.downArrow) { move(1) }
            .onKeyPress(.space) {
                guard store.toggleHighlighted() else { return .ignored }
                takeKeys()
                return .handled
            }
            .onDeleteCommand { store.requestDeleteFromKeyboard() }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard let id = store.moveHighlight(by: step) else { return .ignored }
        takeKeys()
        proxy.scrollTo(id)
        return .handled
    }

    /// A key the list handled: the list holds the keys (taken back from a row or checkbox inside it), and the ring
    /// marks the row they act on.
    private func takeKeys() {
        if focus.wrappedValue != list { focus.wrappedValue = list }
        keys.keyboardDriven = true
    }
}

extension View {
    /// Arrow / Space / Delete handling for an app or leftover list (AppsListKeyboard).
    func appsListKeyboard(keys: AppsListKeys, focus: FocusState<ApplicationsStore.SelectionKind?>.Binding,
                          list: ApplicationsStore.SelectionKind, restore: Binding<ApplicationsStore.SelectionKind?>,
                          store: ApplicationsStore, proxy: ScrollViewProxy) -> some View {
        modifier(AppsListKeyboard(keys: keys, focus: focus, list: list, restore: restore, store: store, proxy: proxy))
    }
}
