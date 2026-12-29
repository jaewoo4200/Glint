import GlintCore
import SwiftUI

/// What the apps scan has delivered so far, read from the store (one value, so the stage rules are testable without
/// a view).
struct AppsScanProgress: Equatable {
    /// The first `.listed` event landed (names, versions; sizes still provisional).
    var listed: Bool
    /// The catalog stream completed: sizes and signing are known.
    var catalogFinished: Bool
    /// Overviews since the catalog completed: 1 = the unused apps, 2 = the leftovers, then the installers.
    var stepsAfterCatalog: Int
    /// Every leftover resource has its size (the live scanner yields the groups first and sizes them after).
    var leftoversSized: Bool
    /// The last overview arrived (or the catalog failed and the scan stopped there).
    var complete: Bool
    /// Apps of the store whose bundle size is measured (not Spotlight's provisional figure) / apps listed. The live
    /// scanner hands the store its apps only at `.listed` (all provisional) and with the completed catalog, so on a real
    /// Mac `measured` stays 0 for the whole 크기 재기 stage; it counts up only if a scanner delivers apps in between.
    /// Both count the apps browse's 전체 counts (system apps left out, `countedAppsThisScan`), so the ring's "N개"
    /// and the browse header's "앱 N개" are one number (§12.2).
    var measured: Int
    var total: Int

    init(listed: Bool, catalogFinished: Bool, stepsAfterCatalog: Int, leftoversSized: Bool, complete: Bool,
         measured: Int = 0, total: Int = 0) {
        self.listed = listed
        self.catalogFinished = catalogFinished
        self.stepsAfterCatalog = stepsAfterCatalog
        self.leftoversSized = leftoversSized
        self.complete = complete
        self.measured = measured
        self.total = total
    }

    /// Only what THIS scan delivered counts: on a rescan the store still holds the previous scan's apps and complete
    /// overview until the new stream's first overview lands (`overviewsThisScan == 0`), and none of it may check a
    /// stage, fill an arc or show a count.
    init(_ store: ApplicationsStore) {
        let delivered = store.overviewsThisScan > 0
        let apps = store.countedAppsThisScan
        self.init(listed: delivered && (!store.appsThisScan.isEmpty || store.catalogFinished),
                  catalogFinished: store.catalogFinished,
                  stepsAfterCatalog: store.overviewStepsAfterCatalog,
                  leftoversSized: delivered
                      && store.leftovers.allSatisfy { $0.resources.allSatisfy { $0.bytes != nil || $0.tccProtected } },
                  complete: delivered && store.overview?.isComplete == true,
                  measured: apps.filter { !$0.bundleBytesIsProvisional }.count,
                  total: apps.count)
    }
}

/// The five stages of the apps scan, in the order the scanners deliver them. A stage shows done only when this scan's
/// data for it is known (`AppsScanProgress(store)` ignores what a previous scan left in the store) AND every stage
/// before it is done, so the list and the ring fill in order and never check work this scan has not done (DESIGN.md
/// §13); the first stage not done is the active one, the rest wait.
enum AppsScanStage: CaseIterable {
    case listing, sizing, unused, leftovers, installers

    static let all = AppsScanStage.allCases

    /// Known on its own (before the in-order rule).
    private func isKnown(_ s: AppsScanProgress) -> Bool {
        if s.complete { return true }
        switch self {
        case .listing: return s.listed
        case .sizing: return s.catalogFinished
        case .unused: return s.catalogFinished && s.stepsAfterCatalog >= 1
        case .leftovers: return s.catalogFinished && (s.stepsAfterCatalog >= 3 || (s.stepsAfterCatalog >= 2 && s.leftoversSized))
        case .installers: return false
        }
    }

    func isDone(_ s: AppsScanProgress) -> Bool {
        Self.all.prefix { $0 != self }.allSatisfy { $0.isKnown(s) } && isKnown(s)
    }

    static func active(_ s: AppsScanProgress) -> AppsScanStage? { all.first { !$0.isDone(s) } }
    static func doneCount(_ s: AppsScanProgress) -> Int { all.filter { $0.isDone(s) }.count }
    static func doneCount(_ store: ApplicationsStore) -> Int { doneCount(AppsScanProgress(store)) }

    var title: String {
        switch self {
        case .listing: L("앱 목록", "App list")
        case .sizing: L("크기 재기", "Measure size")
        case .unused: L("안 쓰는 앱", "Unused apps")
        case .leftovers: L("잔여 파일", "Leftovers")
        case .installers: L("설치 파일", "Installers")
        }
    }

    func value(_ store: ApplicationsStore, _ s: AppsScanProgress) -> String {
        switch self {
        case .listing: L("앱 \(AppsCopy.count(store.countedAppsThisScan.count))개", "\(AppsCopy.count(store.countedAppsThisScan.count)) apps")
        case .sizing: Self.sizingValue(done: isDone(s), s, totalBytes: store.countedAppsThisScan.reduce(0) { $0 + ($1.totalBytes ?? 0) })
        case .unused: L("\(AppsCopy.count(store.unusedApps.count))개", "\(AppsCopy.count(store.unusedApps.count))")
        case .leftovers: L("\(AppsCopy.count(store.leftovers.count))그룹 · \(AppsCopy.bytes(store.leftoversBytes))", "\(AppsCopy.count(store.leftovers.count)) groups · \(AppsCopy.bytes(store.leftoversBytes))")
        case .installers: L("\(AppsCopy.count(store.installers.count))개 · \(AppsCopy.bytes(store.installersBytes))", "\(AppsCopy.count(store.installers.count)) · \(AppsCopy.bytes(store.installersBytes))")
        }
    }

    /// 크기 재기's value. Active: the app count until a measured app has really reached the store, then measured/listed
    /// (never a frozen "0/N" that reads as a stalled scan). Done: the measured total, or "크기 모름" when no app was
    /// measured (a failed catalog ends the scan with Spotlight's provisional figures only, never a 0-byte total).
    static func sizingValue(done: Bool, _ s: AppsScanProgress, totalBytes: ByteCount) -> String {
        if done {
            if s.total == 0 { return L("앱 없음", "No apps") }
            return s.measured == 0 ? L("크기 모름", "Unknown size") : AppsCopy.bytes(totalBytes)
        }
        return s.measured == 0 ? L("앱 \(AppsCopy.count(s.total))개", "\(AppsCopy.count(s.total)) apps") : "\(AppsCopy.count(s.measured))/\(AppsCopy.count(s.total))"
    }

    func state(_ store: ApplicationsStore, _ s: AppsScanProgress) -> GlintStageState {
        if isDone(s) { return .done(value(store, s)) }
        return Self.active(s) == self ? .active(value(store, s)) : .waiting
    }

    /// One arc per stage: done = 1, everything else 0, except 크기 재기 once measured apps reach the store (measured /
    /// listed; see `measured`: on the live scanner that happens with the completed catalog, so there the arc goes from
    /// empty to full in one step). No arc shows work nobody measured: the running stage's comet says it is working.
    static func segments(_ s: AppsScanProgress) -> [Double] {
        let active = active(s)
        return all.map { stage in
            if stage.isDone(s) { return 1 }
            guard stage == active, stage == .sizing, s.total > 0, s.measured > 0 else { return 0 }
            return Double(s.measured) / Double(s.total)
        }
    }

    /// Stages with no known total: the ring draws no fill while they run and its comet loops their whole arc (a still
    /// quarter arc under Reduce Motion). 크기 재기 is one until a measured app gives it a fraction.
    static func indeterminateStages(_ s: AppsScanProgress) -> Set<Int> {
        Set(all.indices.filter { all[$0] != .sizing || s.measured == 0 })
    }

    /// The running stage's arc, for the ring's comet (its fraction is 0 until it reports one).
    static func activeIndex(_ s: AppsScanProgress) -> Int? {
        active(s).flatMap { all.firstIndex(of: $0) }
    }

    static func headline(_ s: AppsScanProgress) -> String {
        switch active(s) {
        case .listing?: L("앱 목록을 읽는 중", "Reading app list")
        case .sizing?: L("앱 크기를 재는 중", "Measuring apps")
        case .unused?: L("안 쓰는 앱을 찾는 중", "Finding unused apps")
        case .leftovers?: L("지운 앱이 남긴 파일을 찾는 중", "Finding app leftovers")
        case .installers?: L("설치 파일을 찾는 중", "Finding installers")
        case nil: L("찾은 것을 정리하는 중", "Organizing results")
        }
    }
}

/// 앱 scanning: apps counted as they list (the ring's centre), the stages as rows, the safety line.
/// Bar: [앱 N개 · 5단계 중 N단계 끝남][중지] (drawn by the shell from ShellBarState.apps).
struct AppsScanningView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.applications
        let progress = AppsScanProgress(store)
        let headline = AppsScanStage.headline(progress)
        let done = AppsScanStage.doneCount(progress)
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            ScanProgressRing(segments: AppsScanStage.segments(progress), diameter: GlintTheme.Size.progressRing,
                             lineWidth: GlintTheme.Size.progressRingLine, sweeping: true,
                             indeterminateStages: AppsScanStage.indeterminateStages(progress),
                             activeStage: AppsScanStage.activeIndex(progress),
                             accessibilityValueText: L("\(AppsScanStage.all.count)단계 중 \(done)단계 끝남, 앱 \(AppsCopy.count(progress.total))개", "\(done) of \(AppsScanStage.all.count) steps complete, \(AppsCopy.count(progress.total)) apps")) {
                VStack(spacing: 0) {
                    // This scan's apps only: a rescan starts at 0, not at the previous scan's count.
                    GlintNumeral(value: AppsCopy.count(progress.total), unit: L("개", " items"), size: .ring)
                    Text(L("찾은 앱", "Apps found")).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                }
                .animation(AppsMotion.count(reduceMotion: a.reduceMotion), value: progress.total)
            }
            VStack(alignment: .leading, spacing: 0) {
                // Secondary ink: the centred column sits outside the backdrop's quiet zone, where accentText and
                // tertiary fall below 4.5:1 on the vivid sky (DESIGN.md §3.2).
                GlintEyebrow(ko: L("앱", "Apps"), en: "scanning")
                Text(headline)
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .padding(.top, GlintTheme.Space.s)
                    .contentTransition(.opacity)
                    .animation(AppsMotion.stage(reduceMotion: a.reduceMotion), value: headline)
                Text(L("아직 아무것도 지우지 않아요. 다 찾은 다음 보여 드릴게요.", "Nothing has been deleted. Results will appear after the scan."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .padding(.top, GlintTheme.Space.m)
                VStack(spacing: 0) {
                    ForEach(Array(AppsScanStage.all.enumerated()), id: \.offset) { index, stage in
                        if index > 0 { GlintHairline() }
                        // The row cross-fades its mark and rolls its count on a state change by itself (0.18 s).
                        ScanStageRow(title: stage.title, state: stage.state(store, progress))
                    }
                }
                .appsStageListPanel()
                .padding(.top, GlintTheme.Space.xl)
            }
            .frame(maxWidth: 440, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }
}
