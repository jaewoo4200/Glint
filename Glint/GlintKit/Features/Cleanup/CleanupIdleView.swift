import GlintCore
import SwiftUI

/// 정리 idle (DESIGN.md §10.2, render shell-smartcare-idle-*), in the idle composition every module shares
/// (GlintIdleLayout: the two columns centred together in the height): left-aligned header, the scan scope (one entry
/// per catalog group), the hero capsule + Return keycap hint, and a side column: the permission panel (when Full Disk
/// Access is missing), the last cleanup with the categories switched off in Settings, the disk as the sidebar counts
/// it, and what Glint keeps to before it deletes anything. All static (idle CPU 0 %); the column drops its last
/// panels when the window is too short for them. Too narrow for both columns (a 900 pt window), the hero keeps its
/// width and the side panels move under it in one scrolling column, so the capsule never loses its label and no scope
/// line is cut (§10.2, §11).
struct CleanupIdleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    /// The detail column's width (0 until measured: the default window has room for both columns).
    @State private var width: CGFloat = 0

    /// The hero column never gets narrower than this (its title, two scope columns and the capsule with its hint).
    static let heroMinWidth: CGFloat = 420
    /// Both columns fit from here: GlintIdleLayout's insets, the hero's minimum, its 48 pt gap and the side column.
    static var twoColumnWidth: CGFloat {
        2 * GlintTheme.Space.contentInset + heroMinWidth + GlintTheme.Space.huge + GlintTheme.Size.sideColumn
    }

    private func presetDescription(_ preset: CleanupPreset) -> String {
        switch preset {
        case .safe: L("안전 · 파일을 휴지통으로만 옮겨요.\n설정에서 정리 방식을 바꿀 수 있어요.", "Safe · Files move to Trash only.\nChange the cleanup method in Settings.")
        case .standard: L("표준 · 일부 캐시는 바로 삭제해요.\n정리 전에 선택한 항목을 확인하세요.", "Standard · Some caches are deleted permanently.\nReview your selection first.")
        case .advanced: L("고급 · 휴지통 비우기와 도구 실행을 허용해요.\n영구 삭제한 항목은 복원할 수 없어요.", "Advanced · Includes tools and emptying Trash.\nPermanent removals cannot be undone.")
        }
    }

    var body: some View {
        let store = model.cleanup
        Group {
            // Chosen by the measured width, never by a minimum size: a minimum on the hero would become the detail
            // column's, and the split view would fold the sidebar away to honour it.
            if width == 0 || width >= Self.twoColumnWidth {
                GlintIdleLayout {
                    hero(store)
                } side: {
                    ViewThatFits(in: .vertical) {
                        rightColumn(disk: true, promises: true)
                        rightColumn(disk: true, promises: false)
                        rightColumn(disk: false, promises: false)
                    }
                }
            } else {
                GlintIdleLayout {
                    ScrollView {
                        VStack(alignment: .leading, spacing: GlintTheme.Space.xxxl) {
                            hero(store)
                            rightColumn(disk: true, promises: true)
                        }
                        .padding(.bottom, GlintTheme.Space.l)
                    }
                    .scrollIndicators(.automatic)
                    .glintScrollFade(height: GlintTheme.Space.xl)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task { await store.loadLastScan() }
    }

    private func hero(_ store: CleanupStore) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GlintEyebrow(ko: L("정리", "Cleanup"), en: "cleanup")
            Text(L("다시 만들어지는 파일만\n골라서 비워요", "Clean up what\napps can rebuild"))
                .font(GlintTheme.Typography.display)
                .foregroundStyle(p.textPrimary)
                .lineSpacing(4)
                .padding(.top, GlintTheme.Space.m)
            Text(presetDescription(store.preset))
                .font(GlintTheme.Typography.body)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                .padding(.top, GlintTheme.Space.l)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                      alignment: .leading, spacing: GlintTheme.Space.l) {
                ForEach(store.groups, id: \.self) { group in
                    CleanupScopeRow(symbol: store.symbol(forGroup: group), title: store.title(forGroup: group),
                                    detail: store.detail(forGroup: group))
                }
            }
            .padding(.top, GlintTheme.Space.xxl)
            // The capsule keeps its label at its own width; the hint moves under it when the row is too narrow.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: GlintTheme.Space.xl) {
                    scanButton(store)
                    keycapHint
                }
                VStack(alignment: .leading, spacing: GlintTheme.Space.l) {
                    scanButton(store)
                    keycapHint
                }
            }
            .padding(.top, GlintTheme.Space.xxxl)
        }
    }

    private func scanButton(_ store: CleanupStore) -> some View {
        HeroScanButton(title: L("스캔 시작", "Start Scan"), detail: L("약 30초", "About 30s"), scopeCount: max(store.groups.count, 1),
                       hint: scopeHint(store)) {
            store.startScan()
        }
        .fixedSize()
    }

    private var keycapHint: some View {
        GlintKeycapHint(key: "⏎", text: L("Return 키로 시작", "Press Return to start"), detail: L("확인하기 전에는 아무것도 지우지 않아요", "Nothing is removed without your approval"))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func rightColumn(disk: Bool, promises: Bool) -> some View {
        VStack(spacing: GlintTheme.Space.xl) {
            if model.fullDiskAccess != .granted {
                CleanupAccessPanel()
            }
            CleanupLastRunPanel()
            if disk, let target = model.startupDisk, let usage = target.usage {
                CleanupDiskPanel(name: target.name, usage: usage)
            }
            if promises {
                CleanupPromisePanel()
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    /// VoiceOver hint of the hero: the groups this scan reads.
    private func scopeHint(_ store: CleanupStore) -> String {
        let names = store.groups.map { store.title(forGroup: $0) }
        let list = names.joined(separator: ", ")
        return L("\(list)\(CleanupCopy.josa(names.last ?? "", "을", "를")) 살펴봐요. 지우기 전에 확인을 받아요.", "Review \(list). You confirm before removal.")
    }
}

/// One scope entry: symbol well, group name, the first categories it reads (up to two lines, never cut).
struct CleanupScopeRow: View {
    let symbol: String
    let title: String
    let detail: String
    @Environment(\.glintPalette) private var p

    var body: some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            // Straight on the sky: the raised chip with the strong hairline (a sunken well all but vanishes there).
            GlintIconWell(symbol: symbol, onSky: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Inline permission panel: which categories need Full Disk Access, and the one way to grant it.
struct CleanupAccessPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        let names = store.categoriesNeedingFullDiskAccess.map { store.title(forCategory: $0.id) }
        VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
            Label(L("전체 디스크 접근 권한이 꺼져 있어요", "Full Disk Access is off"), systemImage: "lock.fill")
                .labelStyle(.titleAndIcon)
                .font(GlintTheme.Typography.headline)
                .foregroundStyle(p.textPrimary)
            Text(names.isEmpty ? L("일부 항목은 이 권한이 있어야 읽을 수 있어요.", "Some items require this permission to read.") : L("\(names.joined(separator: ", "))\(CleanupCopy.josa(names.last ?? "", "은", "는")) 이 권한이 있어야 읽을 수 있어요. 권한 없이 스캔하면 비어 있다고 나와요.", "\(names.joined(separator: ", ")) require this permission and may appear empty without it."))
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await store.openFullDiskAccessSettings() }
            } label: {
                Label(L("시스템 설정 열기", "Open System Settings"), systemImage: "gearshape")
            }
            .buttonStyle(GlintInlineButtonStyle())
            .padding(.top, GlintTheme.Space.xs)
            .accessibilityHint(L("시스템 설정의 전체 디스크 접근 권한 화면을 열어요", "Open Full Disk Access in System Settings"))
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}

/// "지난 스캔": the last Cleanup scan (last-scans document: what it found, not what a run freed) and the categories
/// switched off in Settings.
struct CleanupLastRunPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        let off = store.disabledDefinitions
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            HStack {
                Text(L("지난 스캔", "Last scan")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer()
                if let last = store.lastScan {
                    Text(CleanupFormat.relative(last.finishedAt))
                        .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                }
            }
            if let last = store.lastScan {
                let parts = ByteCountText.split(last.totalBytes)
                GlintNumeral(value: parts.value, unit: parts.unit, size: .tile)
                Text(L("찾음 · \(CleanupFormat.date(last.finishedAt)) · 항목 \(CleanupFormat.count(last.itemCount))개", "Found · \(CleanupFormat.date(last.finishedAt)) · \(CleanupFormat.count(last.itemCount)) items"))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary).monospacedDigit()
            } else {
                Text(L("아직 스캔한 적이 없어요.", "No scans yet.")).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                Text(L("첫 스캔은 보통 30초 안에 끝나고, 확인하기 전에는 아무것도 지우지 않아요.", "The first scan usually takes under 30 seconds. You confirm before anything is removed."))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !off.isEmpty {
                GlintHairline().padding(.vertical, GlintTheme.Space.xs)
                Text(L("설정에서 끈 카테고리 \(off.count)개", "\(off.count) categories disabled in Settings")).font(GlintTheme.Typography.callout.weight(.semibold))
                    .foregroundStyle(p.textPrimary)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(off) { def in
                        HStack(spacing: GlintTheme.Space.s) {
                            Image(systemName: store.symbol(forCategory: def.id))
                                .font(GlintTheme.Typography.glyphRow)
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            Text(store.title(forCategory: def.id))
                                .font(GlintTheme.Typography.callout)
                                .foregroundStyle(p.textSecondary)
                        }
                    }
                }
                SettingsLink {
                    Text(L("설정에서 켜기", "Enable in Settings"))
                }
                .buttonStyle(GlintInlineButtonStyle())
                .padding(.top, GlintTheme.Space.xxs)
            }
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}

/// "디스크": the startup disk as the sidebar footer counts it (사용 중 / 정리 가능 / 남음, decimal GB), so the idle
/// screen's spare height says what there is to win before the scan. The header reads as 점검's disk panel does
/// (eyebrow, free space + "사용 가능", "name · N% 사용"), stacked for the side column; the legend stacks under the bar
/// (one line overflows it). Purgeable is hatched, as in every content bar (§3.3: its 2.0 / 2.6:1 fill never carries
/// the value alone; only the 5 pt sidebar footer draws it solid).
struct CleanupDiskPanel: View {
    let name: String
    let usage: VolumeUsage
    @Environment(\.glintPalette) private var p

    var body: some View {
        let free = ByteCountText.split(usage.free)
        let usedPercent = usage.total > 0 ? Int((Double(usage.used) / Double(usage.total) * 100).rounded(.down)) : 0
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                GlintEyebrow(ko: L("디스크", "Disk"))
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    GlintNumeral(value: free.value, unit: free.unit, size: .tile)
                    Text(L("사용 가능", "Available")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                }
                Text(L("\(name) · \(usedPercent)% 사용", "\(name) · \(usedPercent)% used"))
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            StorageBar(segments: [
                .init(kind: .used, value: Double(usage.used), label: L("사용 중", "In use"), valueText: CleanupFormat.bytes(usage.used)),
                .init(kind: .purgeable, value: Double(usage.purgeable), label: L("정리 가능", "Purgeable"), valueText: CleanupFormat.bytes(usage.purgeable)),
                .init(kind: .free, value: Double(usage.free), label: L("남음", "Left"), valueText: CleanupFormat.bytes(usage.free)),
            ], height: 8, showsLegend: true, legendAxis: .vertical)
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}

/// "지우기 전에 지키는 것": the three promises every run keeps (DESIGN.md §12.1 안전 문구).
struct CleanupPromisePanel: View {
    @Environment(\.glintPalette) private var p

    private static let promises: [(symbol: String, text: String)] = [
        ("checkmark.shield", L("확인하기 전에는 아무것도 지우지 않아요", "Nothing is removed without your approval")),
        ("app.dashed", L("실행 중인 앱의 파일은 건너뛰어요", "Files used by running apps are skipped")),
        ("arrow.uturn.backward", L("휴지통으로 옮긴 것은 되돌릴 수 있어요", "Items in Trash can be restored")),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            Text(L("지우기 전에 지키는 것", "Before you clean")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
                ForEach(Self.promises, id: \.text) { promise in
                    HStack(spacing: GlintTheme.Space.s) {
                        Image(systemName: promise.symbol)
                            .font(GlintTheme.Typography.glyphRow)
                            .foregroundStyle(p.textSecondary)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        Text(promise.text)
                            .font(GlintTheme.Typography.callout)
                            .foregroundStyle(p.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}
