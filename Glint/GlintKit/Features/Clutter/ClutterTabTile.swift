// GlintFeatures · Clutter · ClutterTabTile: one review tab tile (title, caption, numeral, detail line).
import GlintCore
import SwiftUI

/// One tab tile: the whole tile is the button (GlintTileButtonStyle: lift, lit rim, sheen, press dip, focus ring);
/// the current tab carries the accent edge and the "보는 중" badge (shape and text, not colour alone). The badge
/// sits at the end of the numeral row, which has room for it, so it never takes the title's or the caption's
/// width; the title outranks everything else on the tile. `compact` (a narrow row, the 900 pt window): the icon
/// well goes, the current tile's badge takes its caption line (the panel's reason line below says the same), the
/// caption takes its compact wording, and the detail line shortens when the full one would be cut.
struct ClutterTabTile: View {
    let tab: ClutterStore.Tab
    let compact: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    private var store: ClutterStore { model.clutter }
    private var isCurrent: Bool { store.tab == tab }
    private var rollAnimation: Animation? { a.reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.quick) }

    private var title: String {
        switch tab {
        case .large: L("큰 파일", "Large files")
        case .old: L("오래된 파일", "Old files")
        case .duplicates: L("중복", "Duplicates")
        case .similar: ClutterCopy.similarTitle
        case .downloads: ClutterCopy.kindTitle(.download)
        }
    }

    private var copies: Int { tab == .similar ? store.similarCopyCount : store.duplicateCopyCount }

    private func detail(short: Bool = false) -> String {
        ClutterCopy.tileDetail(tab, count: store.count(for: tab), copies: copies, selected: store.selectedCount(in: tab),
                               short: short)
    }

    var body: some View {
        let parts = ByteCountText.split(store.bytes(for: tab))
        Button {
            model.clutter.tab = tab
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                titleRow
                Spacer(minLength: GlintTheme.Space.s)
                numeralRow(parts)
                detailLine
            }
            .padding(compact ? ClutterLayout.tabTileCompactInset : GlintTheme.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: ClutterLayout.tabTileHeight)
            .contentShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.tile, style: .continuous))
        }
        .buttonStyle(GlintTileButtonStyle(isCurrent: isCurrent, focusID: "tile.\(tab.rawValue)"))
        .accessibilityLabel("\(title) \(parts.value) \(parts.unit)")
        .accessibilityValue(detail())
        .accessibilityHint(isCurrent ? L("지금 보는 목록", "Current list") : L("이 목록 보기", "Show list"))
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }

    private var badge: some View { GlintBadge(text: L("보는 중", "Viewing"), tone: .accent).transition(.opacity) }

    private var titleRow: some View {
        let caption = ClutterCopy.tileCaption(tab, largeThresholdMB: store.largeThresholdMB, oldMonths: store.oldMonths,
                                              compact: compact)
        return HStack(alignment: .center, spacing: 10) {
            if !compact {
                GlintIconWell(symbol: ClutterCopy.kindSymbol(ClutterReviewView.kind(of: tab)),
                              size: GlintTheme.Size.iconWellRow, tint: isCurrent ? p.accentText : nil)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                // The caption line keeps its height when the badge takes it, so every tile's numeral sits on the
                // same line.
                Text(caption).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .opacity(compact && isCurrent ? 0 : 1)
                    .overlay(alignment: .leading) {
                        if compact && isCurrent { badge }
                    }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
        }
    }

    private func numeralRow(_ parts: (value: String, unit: String)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
            // An empty tab still opens (its panel says why), but its numeral drops to secondary.
            // Five tiles share the 900 pt window's row: a wide numeral shrinks a little rather than be cut.
            GlintNumeral(value: parts.value, unit: parts.unit, size: .tile, dimmed: store.count(for: tab) == 0)
                .lineLimit(1)
                .minimumScaleFactor(ClutterLayout.tabTileNumeralScale)
            Spacer(minLength: 0)
            if isCurrent && !compact { badge }
        }
    }

    private var detailLine: some View {
        let selected = store.selectedCount(in: tab)
        return ViewThatFits(in: .horizontal) {
            Text(detail()).lineLimit(1)
            Text(detail(short: true)).lineLimit(1)
            Text(ClutterCopy.tileDetailTiny(tab, count: store.count(for: tab), copies: copies, selected: selected))
                .lineLimit(1)
        }
        .font(GlintTheme.Typography.callout)
        .foregroundStyle(p.textSecondary)
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(rollAnimation, value: selected)
        .padding(.top, 1)
    }
}
