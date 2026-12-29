import GlintCore
import SwiftUI

/// 성능 idle, in the design system's shared idle composition (GlintIdleLayout: the hero column and the side column
/// centred together in the height, as 앱 and 정리 have it): what the scan looks at (one scope cell per scan stage, so
/// the cells and the hero ring's arcs are the same three: maintenance tasks, login and background items, heavy
/// processes), the safety promise, the hero, and on the right what the last scan of this session found (once there is
/// one) over a short panel of what changes and what never does, by the helper as it is now. Too narrow for both
/// columns (the 900 pt window), the hero keeps its width and the panels move under it in one column that scrolls when
/// it is taller than the window, as 앱 and 정리 do: the title, the scope lines and the capsule's label are never cut
/// (§10.2, §11). Fully static: no clock, no animation (CPU 0 %).
struct PerformanceIdleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    /// The detail column's size (zero until measured: the default window has room for both columns).
    @State private var size: CGSize = .zero

    /// The hero column's narrowest width beside the side column: the body's first line, two scope cells a row without
    /// breaking a detail line ("CPU 25 % 이상 또는 메모리 1 GB 이상"), the capsule with its keycap hint.
    static let heroMinWidth: CGFloat = 490
    /// The stacked column's widest (hero and panels under it).
    static let stackedMaxWidth: CGFloat = 640
    /// Both columns fit from here: GlintIdleLayout's insets, the hero's minimum, its gap and the side column.
    static var twoColumnWidth: CGFloat {
        2 * GlintTheme.Space.contentInset + heroMinWidth + GlintTheme.Space.huge + GlintTheme.Size.sideColumn
    }

    var body: some View {
        Group {
            // Chosen by the measured width, never by a minimum size (a minimum on the hero would become the detail
            // column's, and the split view would fold the sidebar away to honour it).
            if size.width == 0 || size.width >= Self.twoColumnWidth {
                GlintIdleLayout {
                    hero
                } side: {
                    VStack(spacing: GlintTheme.Space.gridGap) {
                        if let last = model.performance.lastSummary {
                            PerformanceLastScanPanel(summary: last)
                        }
                        PerformanceLimitsPanel(helper: model.helper.status)
                    }
                }
            } else {
                // One hierarchy either way: the capsule, which carries Return, exists once.
                ScrollView {
                    GlintIdleLayout(heroMaxWidth: Self.stackedMaxWidth) {
                        VStack(alignment: .leading, spacing: GlintTheme.Space.xxxl) {
                            hero
                            HStack(alignment: .top, spacing: GlintTheme.Space.gridGap) {
                                if let last = model.performance.lastSummary {
                                    PerformanceLastScanPanel(summary: last)
                                }
                                PerformanceLimitsPanel(helper: model.helper.status)
                            }
                        }
                    }
                    .frame(minHeight: size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            GlintEyebrow(ko: PerformanceCopy.eyebrow, en: "performance")
            Text(L("로그인 항목과 유지관리 작업을\n한곳에서 살펴볼게요", "Manage login items\nand maintenance"))
                .font(GlintTheme.Typography.display)
                .foregroundStyle(p.textPrimary)
                .lineSpacing(GlintTheme.Space.xs)
                .padding(.top, GlintTheme.Space.m)
                .accessibilityAddTraits(.isHeader)
            Text(L("Mac에 로그인할 때 함께 켜지는 앱과 백그라운드 작업, Time Machine 로컬 스냅샷,\nmacOS가 스스로 비울 수 있는 공간, 지금 무거운 프로세스를 살펴봐요.", "Check login apps, background tasks and local Time Machine snapshots.\nSee purgeable space and resource-intensive processes."))
                .font(GlintTheme.Typography.body)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(GlintTheme.Typography.hangulLineSpacing + GlintTheme.Space.xxs)
                .padding(.top, GlintTheme.Space.l)
            Label(PerformanceCopy.safety, systemImage: "hand.raised.fill")
                .font(GlintTheme.Typography.callout.weight(.semibold))
                .foregroundStyle(p.warningText)
                .padding(.top, GlintTheme.Space.m)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                      alignment: .leading, spacing: GlintTheme.Space.l) {
                ForEach(PerformanceStore.Stage.allCases) { stage in
                    let cell = PerformanceCopy.idleScope(stage)
                    scope(symbol: cell.symbol, title: cell.title, detail: cell.detail)
                }
            }
            .padding(.top, GlintTheme.Space.xxl)
            // The capsule keeps its label at its own width (the hero column is never narrower than heroMinWidth, so
            // the hint always fits beside it).
            HStack(spacing: GlintTheme.Space.xl) {
                scanButton
                keycapHint
            }
            .padding(.top, GlintTheme.Space.xxxl)
        }
    }

    private var scanButton: some View {
        HeroScanButton(title: L("스캔 시작", "Start Scan"), detail: L("몇 초", "A few seconds"), scopeCount: PerformanceStore.Stage.allCases.count,
                       hint: L("유지관리 작업과 로그인 항목, 무거운 프로세스를 살펴봐요. 바꾸기 전에 확인을 받아요.", "Review maintenance, login items and busy processes. Confirm before making changes.")) {
            model.performance.startScan()
        }
        .fixedSize()
    }

    private var keycapHint: some View {
        GlintKeycapHint(key: "⏎", text: L("Return 키로 시작", "Press Return to start"), detail: L("스캔은 읽기만 하고 아무것도 고르지 않아요", "Scanning reads only. Nothing is selected automatically."))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func scope(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            GlintIconWell(symbol: symbol, size: GlintTheme.Size.iconWell, onSky: true)
            VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                Text(title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                // Two lines, always: the idle column never squeezes a two-line scope down to one (and a narrow window
                // shortens each line rather than stacking more of them).
                Text(detail).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Space.xxs)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// "지난번 살펴본 결과": what the last scan of this session found and how much the run after it applied, so the idle
/// screen carries data once there is some (the store keeps it across 완료).
struct PerformanceLastScanPanel: View {
    let summary: PerformanceStore.ScanSummary
    @Environment(\.glintPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
            // The heading is the title and its date only; the lines below are elements of their own, so VoiceOver
            // does not read the whole panel as one heading.
            // The date whole beside the title; in a narrow panel without its year (the scan is this session's), and
            // under the title when even that does not fit.
            ViewThatFits(in: .horizontal) {
                header(date: PerformanceCopy.dateTime(summary.scannedAt))
                header(date: PerformanceCopy.shortDateTime(summary.scannedAt))
                VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                    title
                    date(PerformanceCopy.shortDateTime(summary.scannedAt))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("지난번 살펴본 결과, \(PerformanceCopy.dateTime(summary.scannedAt))", "Last scan, \(PerformanceCopy.dateTime(summary.scannedAt))"))
            .accessibilityAddTraits(.isHeader)
            line(symbol: "power", text: L("로그인 · 백그라운드 항목 \(PerformanceCopy.count(summary.itemCount))개", "\(PerformanceCopy.count(summary.itemCount)) login and background items"),
                 detail: L("바꿀 수 있음 \(PerformanceCopy.count(summary.actionableCount))개", "\(PerformanceCopy.count(summary.actionableCount)) available"))
            line(symbol: "clock.arrow.circlepath", text: L("로컬 스냅샷 \(PerformanceCopy.count(summary.snapshotCount))개", "\(PerformanceCopy.count(summary.snapshotCount)) local snapshots"), detail: nil)
            if let applied = summary.appliedCount {
                line(symbol: "checkmark.circle", text: L("적용한 작업 \(PerformanceCopy.count(applied))개", "\(PerformanceCopy.count(applied)) tasks applied"), detail: nil)
            }
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
        .accessibilityElement(children: .contain)
    }

    private var title: some View {
        Text(L("지난번 살펴본 결과", "Last scan results")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary).lineLimit(1)
    }

    private func date(_ text: String) -> some View {
        Text(text).font(GlintTheme.Typography.captionNumeral).foregroundStyle(p.textSecondary).lineLimit(1)
    }

    private func header(date text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
            title
            Spacer(minLength: GlintTheme.Space.s)
            date(text)
        }
    }

    /// A fact, with its secondary detail under it (beside it, the detail would take the count off the fact).
    private func line(symbol: String, text: String, detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
            Image(systemName: symbol).font(GlintTheme.Typography.glyphRow).foregroundStyle(p.textSecondary)
                .frame(width: GlintTheme.Space.l + GlintTheme.Space.xxs)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(text).font(GlintTheme.Typography.bodyNumeral).foregroundStyle(p.textPrimary)
                if let detail {
                    Text(detail).font(GlintTheme.Typography.captionNumeral).foregroundStyle(p.textSecondary)
                }
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "바꾸는 범위": what a run may change, by the privileged helper as it is now (AppModel's HelperStore, the status
/// 설정 › 일반 shows, re-read whenever Glint comes back to the front; never the last scan's copy, which is stale before
/// the first scan). With the helper on, admin work (DNS, Spotlight, /Library items) runs through it after the sheet;
/// without it, the panel says what the helper would need and that only the user's own area changes. Protected items
/// stay locked either way.
struct PerformanceLimitsPanel: View {
    let helper: HelperStatus
    @Environment(\.glintPalette) private var p

    var body: some View {
        let admin = PerformanceCopy.limitsAdminRow(helper)
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            Text(L("바꾸는 범위", "Scope")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                .accessibilityAddTraits(.isHeader)
            row(symbol: "lock.shield", title: admin.title, detail: admin.detail)
            if !helper.isEnabled {
                GlintHairline()
                row(symbol: "person.crop.circle", title: L("지금은 사용자 영역만", "User items only"),
                    detail: L("바꾸는 건 내 LaunchAgents와 로그인할 때 여는 항목뿐이에요.", "Only your LaunchAgents and login items can be changed."))
            }
            GlintHairline()
            row(symbol: "lock.fill", title: L("보호된 항목은 잠가 둬요", "Protected items are locked"),
                detail: L("Apple, 보안, VPN, 기기 관리 항목은 고를 수 없어요.", "Apple, security, VPN and management items are locked."))
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    private func row(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            Image(systemName: symbol)
                .font(GlintTheme.Typography.glyphRow)
                .foregroundStyle(p.textSecondary)
                .frame(width: GlintTheme.Space.l + GlintTheme.Space.xxs)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                Text(title).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                Text(detail).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Space.xxs)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
