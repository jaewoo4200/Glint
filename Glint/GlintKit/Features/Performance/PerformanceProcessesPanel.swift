import AppKit
import GlintCore
import SwiftUI

/// "무거운 프로세스" (D7-3a): what is busy right now, under the login items in the results' right column. Information,
/// not work to do: nothing is preselected, nothing counts toward the sidebar badge. The header says what makes a row
/// heavy and what checking one does (the panel's verb: a checked app is quit, a helper gets a termination request,
/// only after the sheet). One row per heavy process, busiest first: the app icon (or a symbol for a helper), the name
/// (its start kept, the whole name on hover), what the row is (앱 / 헬퍼) or, once checked, what will happen to it
/// (종료 / 종료 요청), CPU (busy cores × 100 %) and memory (ByteCountText). A narrow window (`narrow`, the 900 pt
/// minimum) drops that word, shows a protected row's badge as its lock alone and tightens the number columns, so the
/// name keeps its room. The whole row toggles its
/// checkbox (GlintCheckRow); a protected row (system, another user, Glint itself) shows its badge and a disabled
/// checkbox picture and says why on hover. The panel takes at most `maxHeight` (its header measured, the rows
/// scrolling past the rest), so the login-items Table above keeps its room.
struct PerformanceProcessesPanel: View {
    var maxHeight: CGFloat
    var narrow = false
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @State private var headerHeight: CGFloat = 0

    static let rowHeight: CGFloat = 34
    private static let iconSize: CGFloat = 18

    private var cpuColumn: CGFloat { narrow ? 50 : 64 }
    private var memoryColumn: CGFloat { narrow ? 56 : 72 }

    var body: some View {
        let store = model.performance
        let rows = store.processes
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                header(store)
                GlintHairline()
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            if rows.isEmpty {
                let empty = PerformanceCopy.processesEmpty(store)
                HStack(spacing: GlintTheme.Space.s) {
                    Image(systemName: empty.symbol).font(GlintTheme.Typography.glyphRow).foregroundStyle(p.textSecondary)
                        .accessibilityHidden(true)
                    Text(empty.text).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                }
                .padding(.horizontal, GlintTheme.Space.xl)
                .frame(maxWidth: .infinity, minHeight: GlintTheme.Space.itemRowHeight, alignment: .leading)
                .accessibilityElement(children: .combine)
            } else {
                let content = CGFloat(rows.count) * Self.rowHeight + 2 * GlintTheme.Space.xs
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(rows) { process in
                            row(process, store: store)
                        }
                    }
                    .padding(.vertical, GlintTheme.Space.xs)
                    // Checkboxes line up with the header's text; the rows' hover frost stops 8 pt from the panel edge.
                    .padding(.horizontal, GlintTheme.Space.xl - GlintTheme.Space.s)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                // The last row fades at the panel's edge while more is below (it reads as scrolled away, not cut).
                .glintScrollFade(height: GlintTheme.Space.l)
                .frame(height: min(content, max(maxHeight - headerHeight, Self.rowHeight * 2)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .glintPanel()
        .accessibilityElement(children: .contain)
    }

    /// Title with the number columns' names on its line, then the rule and the verb at the panel's full width (the
    /// rule's "how it was measured" moves to its hover text when the window is narrow).
    private func header(_ store: PerformanceStore) -> some View {
        let rule = PerformanceCopy.processesRule + " · " + PerformanceCopy.processesMeasure
        return VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.m) {
                Text(PerformanceCopy.processesTitle).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: GlintTheme.Space.s)
                if !store.processes.isEmpty {
                    Group {
                        Text("CPU").frame(width: cpuColumn, alignment: .trailing)
                        Text(L("메모리", "Memory")).frame(width: memoryColumn, alignment: .trailing)
                    }
                    .font(GlintTheme.Typography.caption.weight(.semibold))
                    .foregroundStyle(p.textSecondary)
                    .accessibilityHidden(true)
                }
            }
            Text(narrow ? PerformanceCopy.processesRule : rule)
                .font(GlintTheme.Typography.callout)
                .monospacedDigit()
                .foregroundStyle(p.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(rule)
                .accessibilityLabel(rule)
            if !store.processes.isEmpty {
                Label(PerformanceCopy.processesNote, systemImage: "xmark.circle")
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(PerformanceCopy.processesNoteHelp)
                    .accessibilityHint(PerformanceCopy.processesNoteHelp)
            }
        }
        .padding(.horizontal, GlintTheme.Space.xl)
        .padding(.top, GlintTheme.Space.m + GlintTheme.Space.xxs)
        .padding(.bottom, GlintTheme.Space.s)
    }

    private func row(_ process: ProcessLoad, store: PerformanceStore) -> some View {
        let locked = !store.canSelect(process)
        return GlintCheckRow(state: store.isChecked(process) ? .on : .off,
                                   label: PerformanceCopy.processLabel(process), disabled: locked,
                                   height: Self.rowHeight, action: { store.toggle(process) }) {
            icon(process)
            HStack(spacing: GlintTheme.Space.xs + GlintTheme.Space.xxs) {
                Text(process.name)
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(locked ? p.textSecondary : p.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if let protection = process.protection {
                    // A narrow window keeps the lock and says the rest on hover (the row's hover text names why).
                    if narrow {
                        Image(systemName: "lock.fill")
                            .font(GlintTheme.Typography.glyphLock)
                            .foregroundStyle(p.textSecondary)
                            .accessibilityLabel(PerformanceCopy.processProtectionTitle(protection))
                    } else {
                        GlintBadge(text: PerformanceCopy.processProtectionTitle(protection), symbol: "lock.fill")
                    }
                } else if !narrow {
                    Text(PerformanceCopy.processRowWord(process, checked: store.isChecked(process)))
                        .font(GlintTheme.Typography.caption.weight(store.isChecked(process) ? .semibold : .regular))
                        .foregroundStyle(store.isChecked(process) ? p.textPrimary : p.textSecondary)
                        .fixedSize()
                }
            }
            Spacer(minLength: GlintTheme.Space.xs)
            Text(PerformanceCopy.cpu(process))
                .font(GlintTheme.Typography.bodyNumeral)
                .monospacedDigit()
                .foregroundStyle(p.textPrimary)
                .frame(width: cpuColumn, alignment: .trailing)
            Text(ByteCountText.text(process.memoryBytes))
                .font(GlintTheme.Typography.bodyNumeral)
                .monospacedDigit()
                .foregroundStyle(p.textPrimary)
                .frame(width: memoryColumn, alignment: .trailing)
        }
        .help("\(process.name)\n\(PerformanceCopy.processKind(process))")
        .accessibilityHint(PerformanceCopy.processKind(process))
    }

    @ViewBuilder
    private func icon(_ process: ProcessLoad) -> some View {
        if let bundle = process.bundleURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: bundle.path(percentEncoded: false)))
                .resizable()
                .interpolation(.high)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .accessibilityHidden(true)
        } else {
            Image(systemName: process.protection == .system ? "gearshape.2" : "terminal")
                .font(GlintTheme.Typography.glyphRow)
                .foregroundStyle(p.textSecondary)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .accessibilityHidden(true)
        }
    }
}
