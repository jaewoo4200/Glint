import GlintCore
import SwiftUI

/// 앱 idle (the shared idle composition, GlintIdleLayout: hero column and side panel centred together in the column's
/// height): what the scan looks at, the hero + keycap hint, and the last scan panel with the Full Disk Access note.
///
/// Width (§10.2, §11): the side panel keeps its 300 pt only while the hero column keeps `heroMinimum` beside it;
/// narrower (the 900 pt minimum window), the panel moves under the hero at full width and the column scrolls when it
/// is taller than the window. The hero capsule never shrinks (ring + "스캔 시작" + time, §10.2): when the keycap hint
/// does not fit beside it, the hint goes under it. Request filed: the same rule inside GlintIdleLayout for every module.
struct AppsIdleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    /// The idle column's size (read, not animated).
    @State private var size: CGSize = .zero

    /// The hero column's narrowest width beside the side panel: two scope chips per row without breaking a detail.
    static let heroMinimum: CGFloat = 480
    /// The capsule (~215 pt) + gap + keycap hint (~260 pt) on one line.
    static let heroLineWidth: CGFloat = 500
    static let heroMaxWidth: CGFloat = 560
    static let stackedHeroMaxWidth: CGFloat = 640

    /// Side by side when the hero column keeps `heroMinimum` next to the panel (GlintIdleLayout's insets and gap).
    static func sideBySide(_ width: CGFloat) -> Bool {
        width == 0 || width - 2 * GlintTheme.Space.contentInset - GlintTheme.Space.huge - GlintTheme.Size.sideColumn >= heroMinimum
    }

    static func heroWidth(_ width: CGFloat) -> CGFloat {
        guard width > 0 else { return heroMaxWidth }
        let inner = width - 2 * GlintTheme.Space.contentInset
        return sideBySide(width) ? min(heroMaxWidth, inner - GlintTheme.Space.huge - GlintTheme.Size.sideColumn)
            : min(stackedHeroMaxWidth, inner)
    }

    var body: some View {
        let store = model.applications
        let hintBelow = Self.heroWidth(size.width) < Self.heroLineWidth
        Group {
            if Self.sideBySide(size.width) {
                GlintIdleLayout {
                    hero(store, hintBelow: hintBelow)
                } side: {
                    AppsLastScanPanel()
                }
            } else {
                // The panel under the hero, centred in the column's height while it fits, scrolling when the two are
                // taller than the window (one hierarchy: the capsule, which carries Return, exists once).
                ScrollView {
                    stacked(store, hintBelow: hintBelow)
                        .frame(minHeight: size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .task { await store.loadLastScan() }
    }

    private func stacked(_ store: ApplicationsStore, hintBelow: Bool) -> some View {
        GlintIdleLayout(heroMaxWidth: Self.stackedHeroMaxWidth) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xxxl) {
                hero(store, hintBelow: hintBelow)
                AppsLastScanPanel()
                    .frame(maxWidth: Self.stackedHeroMaxWidth, alignment: .leading)
            }
        }
    }

    private func hero(_ store: ApplicationsStore, hintBelow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GlintEyebrow(ko: Module.applications.plainTitle, en: Module.applications.eyebrowEnglish)
            Text(L("앱과 그 흔적을\n깔끔하게 지워요", "Remove apps\nand their leftovers"))
                .font(GlintTheme.Typography.display)
                .foregroundStyle(p.textPrimary)
                .lineSpacing(4)
                .padding(.top, GlintTheme.Space.m)
            Text(L("설치된 앱을 크기와 마지막 사용일로 살펴보고,\n지운 앱이 남긴 파일과 내려받은 설치 파일도 찾아요.", "Review apps by size and last use.\nFind leftovers and downloaded installers."))
                .font(GlintTheme.Typography.body)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                .padding(.top, GlintTheme.Space.l)
            // Two chips per row while each keeps ~230 pt (a detail such as ".dmg · .pkg · .zip" never breaks mid-token),
            // one per row below that.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), alignment: .topLeading)],
                      alignment: .leading, spacing: GlintTheme.Space.l) {
                scope(symbol: "moon.zzz", title: L("안 쓰는 앱", "Unused apps"), detail: L("\(store.unusedDays)일 넘게 열지 않은 앱", "Apps unopened for over \(store.unusedDays) days"))
                scope(symbol: "folder.badge.questionmark", title: L("잔여 파일", "Leftovers"), detail: L("지운 앱이 남긴 설정 · 캐시", "Settings and caches from removed apps"))
                scope(symbol: "shippingbox", title: L("설치 파일", "Installers"), detail: L("내려받은 .dmg · .pkg · .zip", "Downloaded .dmg · .pkg · .zip"))
                scope(symbol: "trash", title: L("앱 삭제", "Uninstall"), detail: L("앱과 관련 파일을 함께 휴지통으로", "Move apps and related files to Trash"))
            }
            .padding(.top, GlintTheme.Space.xxl)
            heroAction(store, hintBelow: hintBelow)
                .padding(.top, GlintTheme.Space.xxxl)
        }
    }

    /// The capsule at its own width (ring + "스캔 시작" + time) and the keycap hint beside it, or under it when the
    /// column is narrow. One capsule either way (it carries the Return shortcut).
    private func heroAction(_ store: ApplicationsStore, hintBelow: Bool) -> some View {
        let layout = hintBelow ? AnyLayout(VStackLayout(alignment: .leading, spacing: GlintTheme.Space.m))
            : AnyLayout(HStackLayout(spacing: GlintTheme.Space.xl))
        return layout {
            HeroScanButton(title: L("스캔 시작", "Start Scan"), detail: L("약 30초", "About 30s"), scopeCount: 4,
                           hint: L("설치된 앱, 지운 앱이 남긴 파일, 다운로드와 데스크탑의 설치 파일을 살펴봅니다. 지우기 전에 확인을 받아요.", "Check apps, leftovers and installers on your Desktop and in Downloads. You confirm before removal.")) {
                store.scan()
            }
            .fixedSize()
            GlintKeycapHint(key: "⏎", text: L("Return 키로 시작", "Press Return to start"), detail: L("확인하기 전에는 아무것도 지우지 않아요", "Nothing is removed without your approval"))
        }
    }

    private func scope(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            // The 30 pt well beside a headline. The hero column has no panel behind it, so the well sits straight on the
            // aurora: the raised chip with the strong hairline (`onSky`), as in every other module's idle scopes.
            GlintIconWell(symbol: symbol, onSky: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Text(detail).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// "지난 앱 스캔": what the last scan found to reclaim (leftovers + installers), the safety promise, and the Full Disk
/// Access note (containers and group containers are listed by name only without it).
struct AppsLastScanPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.applications
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            HStack {
                Text(L("지난 앱 스캔", "Last app scan")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer()
                if let last = store.lastScan {
                    Text(AppsCopy.relative(last.finishedAt))
                        .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                }
            }
            if let last = store.lastScan {
                let parts = ByteCountText.split(last.totalBytes)
                GlintNumeral(value: parts.value, unit: parts.unit, size: .tile)
                Text(L("정리할 수 있음 · \(AppsCopy.date(last.finishedAt)) · 항목 \(AppsCopy.count(last.itemCount))개", "To review · \(AppsCopy.date(last.finishedAt)) · \(AppsCopy.count(last.itemCount)) items"))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary).monospacedDigit()
                Text(L("잔여 파일과 설치 파일을 더한 크기예요.", "Includes leftovers and installers."))
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
            } else {
                Text(L("아직 앱을 스캔한 적이 없어요.", "No app scans yet.")).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                Text(L("스캔은 보통 30초 안에 끝나고, 확인하기 전에는 아무것도 지우지 않아요.", "Scanning usually takes under 30 seconds. You confirm before removal."))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            GlintHairline().padding(.vertical, GlintTheme.Space.xs)
            promise(symbol: "lock", text: L("시스템 앱은 지우거나 초기화하지 않아요.", "System apps cannot be removed or reset."))
            promise(symbol: "arrow.uturn.backward", text: L("지운 앱은 휴지통에서 통째로 되돌릴 수 있어요.", "Restore removed app bundles from Trash."))
            if model.fullDiskAccess != .granted {
                GlintHairline().padding(.vertical, GlintTheme.Space.xs)
                Label(L("전체 디스크 접근 권한이 없어요", "Full Disk Access is unavailable"), systemImage: "hand.raised.fill")
                    .font(GlintTheme.Typography.callout.weight(.semibold))
                    .foregroundStyle(p.warningText)
                Text(L("컨테이너와 그룹 컨테이너는 이름만 보여요. 크기를 재거나 지울 수 없어요.", "Only container names are visible. Containers and group containers cannot be sized or removed."))
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("권한 설정 열기", "Open Permissions")) { Task { await store.openFullDiskAccessSettings() } }
                    .buttonStyle(GlintInlineButtonStyle())
                    .accessibilityHint(L("시스템 설정의 전체 디스크 접근 권한을 열어요", "Open Full Disk Access in System Settings"))
            }
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    private func promise(symbol: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
            Image(systemName: symbol).font(GlintTheme.Typography.glyphInline).foregroundStyle(p.textSecondary)
                .frame(width: 14)
            Text(text).font(GlintTheme.Typography.callout).foregroundStyle(p.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
