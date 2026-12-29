import GlintCore
import SwiftUI

/// 잡동사니 idle (the shared idle composition, GlintIdleLayout: the hero column and the side column centred together in
/// the column's height, as on 정리, 앱 and 성능): what the scan looks for (each scope with its threshold as a number),
/// the safety promise, the hero, and a side column of the search criteria and the last scan. The hero is left-aligned
/// (§10.2) and the side column starts level with the eyebrow (`sideAlignment: .top`). Like every idle screen it is
/// still (§7): nothing reveals; only the scope numbers roll when a picker changes them.
///
/// A narrow column (the 900 pt window) cannot give the hero `ClutterLayout.idleHeroMin` beside the side column: the
/// panels then go under the hero, side by side. GlintIdleLayout keeps its side column at full width at any width
/// (requested); this module stacks on its own until it does. Either composition sits in a scroll view at least as
/// tall as the column (so the default one stays centred and still): a window too short for it scrolls instead of
/// pushing the screen out of the window. Inside the hero, the scopes stack when their row would be cut, the capsule
/// keeps its label at its own width, and the keycap hint goes under the capsule when there is no room beside it.
struct ClutterIdleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The hero column's width as laid out (0 until measured: the hint beside the capsule).
    @State private var heroWidth: CGFloat = 0

    /// The side column goes under the hero when the hero would be narrower than `idleHeroMin` beside it. GlintIdleLayout
    /// lays out [hero][spacer][side] with `Space.huge` between each, inside the content inset.
    static func stacks(width: CGFloat) -> Bool {
        width > 0 && width < 2 * GlintTheme.Space.contentInset + ClutterLayout.idleHeroMin + 2 * GlintTheme.Space.huge
            + GlintTheme.Size.sideColumn
    }

    var body: some View {
        GeometryReader { proxy in
            let stacked = Self.stacks(width: proxy.size.width)
            ScrollView {
                Group {
                    if stacked {
                        VStack(alignment: .leading, spacing: GlintTheme.Space.xxxl) {
                            hero.frame(maxWidth: ClutterLayout.idleHeroMax, alignment: .leading)
                            HStack(alignment: .top, spacing: GlintTheme.Space.gridGap) {
                                ClutterThresholdPanel()
                                ClutterLastScanPanel()
                            }
                        }
                        .padding(.horizontal, GlintTheme.Space.contentInset)
                        .padding(.top, GlintTheme.Space.xxl)
                        .padding(.bottom, GlintTheme.Space.xxxl)
                    } else {
                        GlintIdleLayout(sideAlignment: .top) {
                            hero
                        } side: {
                            VStack(spacing: GlintTheme.Space.gridGap) {
                                ClutterThresholdPanel()
                                ClutterLastScanPanel()
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: stacked ? .top : .center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var hero: some View {
        let store = model.clutter
        // The hint beside the capsule needs the capsule, the gap and the hint's longest line.
        let hintBeside = heroWidth == 0 || heroWidth >= ClutterLayout.idleHintBeside
        return VStack(alignment: .leading, spacing: 0) {
            GlintEyebrow(ko: L("잡동사니", "Clutter"), en: "clutter")
            Text(L("자리만 차지하는 파일을\n한곳에 모아 볼게요", "See what’s taking\nup space"))
                .font(GlintTheme.Typography.display)
                .foregroundStyle(p.textPrimary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, GlintTheme.Space.m)
            Text(L("홈 폴더에서 큰 파일, 사용 기록이 오래된 파일, 똑같은 복사본, 비슷한 사진을 찾아요.\n다운로드 폴더에 받은 항목은 크기와 받은 날로 모두 보여 드리고, 덜 받은 파일도 알려 드려요.\n앱, 사진 보관함, iCloud에 동기화되는 파일은 건너뛰어요.", "Find large and old files, duplicates and similar photos.\nReview Downloads by size and date, including unfinished files.\nApps, photo libraries and iCloud-synced files are skipped."))
                .font(GlintTheme.Typography.body)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, GlintTheme.Space.l)
            Label(ClutterCopy.safety, systemImage: "hand.raised.fill")
                .font(GlintTheme.Typography.callout.weight(.semibold))
                .foregroundStyle(p.warningText)
                .padding(.top, GlintTheme.Space.m)
            // One row while every scope fits on its own line; a column otherwise (never one glyph per line).
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: GlintTheme.Space.l) { scopes(store) }
                VStack(alignment: .leading, spacing: GlintTheme.Space.m) { scopes(store) }
            }
            .padding(.top, GlintTheme.Space.xxl)
            // The pickers in the side column change these numbers: they roll instead of jumping.
            .animation(a.reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.quick), value: store.largeThresholdMB)
            .animation(a.reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.quick), value: store.oldMonths)
            let layout = hintBeside ? AnyLayout(HStackLayout(spacing: GlintTheme.Space.xl))
                                    : AnyLayout(VStackLayout(alignment: .leading, spacing: GlintTheme.Space.l))
            layout {
                // The capsule keeps "스캔 시작 · 전체 검사" whole at any width (§10.2): it takes its own size first.
                HeroScanButton(title: L("스캔 시작", "Start Scan"), detail: store.focusCommonFolders ? L("빠른 검사", "Quick scan") : L("전체 검사", "Full scan"), scopeCount: ClutterScanStage.count,
                               hint: L("홈 폴더에서 큰 파일, 오래된 파일, 중복, 비슷한 사진을 찾고 다운로드 폴더를 보여 줘요. 지우기 전에 확인을 받아요.", "Find large files, old files, duplicates and similar photos. Review Downloads and confirm before removal.")) {
                    store.startScan()
                }
                .fixedSize()
                .layoutPriority(1)
                ClutterScopePicker(store: store)
                    .fixedSize()
            }
            .padding(.top, GlintTheme.Space.xxxl)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { heroWidth = $0 }
    }

    @ViewBuilder
    private func scopes(_ store: ClutterStore) -> some View {
        scope(symbol: ClutterCopy.kindSymbol(.large), title: L("큰 파일", "Large files"),
              value: ClutterCopy.threshold(mb: store.largeThresholdMB), detail: L("이상인 파일", "or larger"))
        scope(symbol: ClutterCopy.kindSymbol(.old), title: L("오래된 파일", "Old files"),
              value: ClutterCopy.months(store.oldMonths), detail: L("넘게 안 연 파일", "since last use"))
        scope(symbol: ClutterCopy.kindSymbol(.duplicate), title: L("중복", "Duplicates"),
              value: ClutterCopy.threshold(mb: ClutterStore.duplicateMinimumMB), detail: L("이상인 복사본", "or larger copies"))
    }

    /// One thing the scan looks for, number first: "큰 파일 / 100 MB 이상인 파일". The well sits straight on the sky
    /// (no panel under the hero column), so it is the raised chip, not a sunken square that would vanish. Its lines
    /// keep their own width (the row of scopes stacks before a line would wrap or be cut).
    private func scope(symbol: String, title: String, value: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            GlintIconWell(symbol: symbol, onSky: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .fixedSize()
                Text("\(Text(value).font(GlintTheme.Typography.numeralInline).foregroundStyle(p.textPrimary)) \(detail)")
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .contentTransition(.numericText())
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// "찾는 기준": the large-file size and the old-file age the next scan uses (saved with the scan).
struct ClutterThresholdPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    private static let sizeOptions = [50, 100, 250, 500, 1000, 5000]
    private static let monthOptions = [3, 6, 12, 24, 36]

    var body: some View {
        @Bindable var store = model.clutter
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            Text(L("찾는 기준", "Criteria")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
            row(title: L("큰 파일", "Large files"), detail: L("이보다 큰 파일", "Larger than")) {
                Picker(L("큰 파일 기준", "Large file threshold"), selection: $store.largeThresholdMB) {
                    ForEach(Self.options(Self.sizeOptions, current: store.largeThresholdMB), id: \.self) { mb in
                        Text(L("\(ClutterCopy.threshold(mb: mb)) 이상", "At least \(ClutterCopy.threshold(mb: mb))")).tag(mb)
                    }
                }
            }
            GlintHairline()
            row(title: L("오래된 파일", "Old files"), detail: L("생성·수정·접근 기록 기준", "Based on creation, edits and last access")) {
                Picker(L("오래된 파일 기준", "Old file threshold"), selection: $store.oldMonths) {
                    ForEach(Self.options(Self.monthOptions, current: store.oldMonths), id: \.self) { m in
                        Text(ClutterCopy.months(m)).tag(m)
                    }
                }
            }
            GlintHairline()
            HStack {
                Text(L("찾는 곳", "Locations")).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                Spacer()
                Label(store.focusCommonFolders ? L("주요 폴더 6곳과 홈 파일", "6 folders and Home files") : L("홈 폴더", "Home folder"), systemImage: "house")
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
            }
            .frame(minHeight: ClutterLayout.criteriaRowMin)
            .accessibilityElement(children: .combine)
            Text(L("\(ClutterCopy.threshold(mb: ClutterStore.oldMinimumMB))보다 작은 오래된 파일과 \(ClutterCopy.threshold(mb: ClutterStore.duplicateMinimumMB))보다 작은 중복은 건너뛰어요.", "Skip old files under \(ClutterCopy.threshold(mb: ClutterStore.oldMinimumMB)) and duplicates under \(ClutterCopy.threshold(mb: ClutterStore.duplicateMinimumMB))."))
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(2)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    private func row<Control: View>(title: String, detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                Text(detail).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
            }
            Spacer(minLength: 8)
            control()
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .monospacedDigit()
        }
    }

    /// The fixed choices plus the stored value when Settings saved one that is not in the list.
    private static func options(_ base: [Int], current: Int) -> [Int] {
        base.contains(current) ? base : (base + [current]).sorted()
    }
}

/// "지난 잡동사니 스캔": what the last scan found (number first), then "찾음 · date · 파일 N개" in the order 점검's and
/// 정리's panels use; first-run copy otherwise. Named for its module, so it never reads as History's "지난 스캔" tab
/// (every module's scans). Fills the idle screen's side column under the criteria with data instead of bare sky.
struct ClutterLastScanPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        // This session's scan first; otherwise the persisted summary (loaded at launch for 점검's idle panel).
        let last = model.clutter.lastScan
            ?? model.checkup.lastScans.filter { $0.module == .clutter }.max { $0.finishedAt < $1.finishedAt }
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("지난 잡동사니 스캔", "Last clutter scan")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer()
                if let last {
                    Text(Self.relative(last.finishedAt))
                        .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                }
            }
            if let last {
                let parts = ByteCountText.split(last.totalBytes)
                GlintNumeral(value: parts.value, unit: parts.unit, size: .tile)
                Text(ClutterCopy.lastScanFacts(last))
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .monospacedDigit()
            } else {
                Text(L("아직 스캔한 적이 없어요.", "No scans yet.")).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                Text(L("파일이 많으면 빠른 검사로 시작해 보세요. 직접 고른 파일만 옮겨요.", "For large folders, try Quick scan first. Only files you choose will move."))
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
        .accessibilityElement(children: .combine)
    }

    /// "어제", "3일 전" (Korean whatever the system language: the labels are Korean-only).
    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(GlintLanguage.locale))
    }
}
