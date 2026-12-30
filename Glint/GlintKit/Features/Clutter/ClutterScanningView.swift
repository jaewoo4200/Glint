import Foundation
import GlintCore
import SwiftUI

/// Scan stages of the clutter scan, from `ClutterProgress.phase` (walk the home folder, hash duplicate candidates,
/// then compare pictures). One ring arc per stage, so the ring and the stage rows cannot disagree (DESIGN.md §10.9). A
/// finished stage is a full arc. The first two stages do not know how far along they are: the walk has no file total
/// up front, and the full digest count is unknown until sampling ends. So those arcs
/// are indeterminate (`ScanProgressRing.indeterminateStages`): a running stage draws no fill, the comet loops its whole
/// arc (Reduce Motion: a still quarter arc), and only a finished stage is full. The picture stage knows its candidates,
/// so its arc fills as they are compared. No percentage is ever shown or read: VoiceOver hears the stage and the counts.
enum ClutterScanStage {
    static let count = 3
    /// The walk and the hash stage have no known total.
    static let indeterminate: Set<Int> = [0, 1]

    static func stagesDone(_ progress: ClutterProgress?) -> Int {
        switch progress?.phase {
        case .hashing?: 1
        case .comparingImages?: 2
        case .done?: 3
        default: 0
        }
    }

    static func summary(_ progress: ClutterProgress?) -> String { L("\(count)단계 중 \(stagesDone(progress))단계 끝남", "\(stagesDone(progress)) of \(count) steps complete") }

    static func title(_ progress: ClutterProgress?) -> String {
        switch progress?.phase {
        case .hashing?: L("똑같은 파일을 확인하는 중", "Checking identical files")
        case .comparingImages?: L("비슷한 사진을 비교하는 중", "Comparing similar photos")
        case .done?: L("찾은 파일을 정리하는 중", "Organizing files")
        default: L("홈 폴더를 살펴보는 중", "Checking home folder")
        }
    }

    /// The ring's arcs: [walk, hash, pictures]. The first two are the real "done" of their stage (1 = finished, 0 =
    /// running or waiting); the picture arc is the share of candidates compared. The ring finds the running one itself.
    static func segments(_ progress: ClutterProgress?) -> [Double] {
        switch progress?.phase {
        case .done?: [1, 1, 1]
        case .comparingImages?: [1, 1, imageFraction(progress)]
        case .hashing?: [1, 0, 0]
        default: [0, 0, 0]
        }
    }

    /// Pictures compared of the candidates (0 before any candidate is known).
    static func imageFraction(_ progress: ClutterProgress?) -> Double {
        guard let progress, progress.imageCandidates > 0 else { return 0 }
        return min(1, Double(progress.imagesCompared) / Double(progress.imageCandidates))
    }

    /// Each running stage says its own verb, the one its title and the screen's title use: the walk looks through
    /// the home folder ("살펴보는 중"), the hash stage confirms which candidates are identical ("확인하는 중"); neither
    /// is "찾는 중", the design system's default.
    static let walkWord = L("살펴보는 중", "Checking")
    static let hashWord = L("확인하는 중", "Checking")
    static let imageWord = L("비교하는 중", "Comparing")

    static func walk(_ progress: ClutterProgress?) -> GlintStageState {
        let seen = L("파일 \((progress?.filesSeen ?? 0).formatted())개", "\((progress?.filesSeen ?? 0).formatted()) files")
        return progress?.phase == .walking || progress == nil ? .active(seen) : .done(seen)
    }

    static func duplicateDetail(_ progress: ClutterProgress?) -> String {
        switch progress?.duplicatePass {
        case .samples(let count, let total):
            L("예비 \(count.formatted()) / \(total.formatted())", "Sample \(count.formatted()) / \(total.formatted())")
        case .full(let count, let total):
            L("대조 \(count.formatted()) / \(total.formatted())", "Full \(count.formatted()) / \(total.formatted())")
        case nil:
            L("후보 \((progress?.duplicateCandidates ?? 0).formatted())개", "\((progress?.duplicateCandidates ?? 0).formatted()) candidates")
        }
    }

    static func hash(_ progress: ClutterProgress?) -> GlintStageState {
        let candidates = L("후보 \((progress?.duplicateCandidates ?? 0).formatted())개", "\((progress?.duplicateCandidates ?? 0).formatted()) candidates")
        switch progress?.phase {
        case .hashing?: return .active(duplicateDetail(progress))
        case .comparingImages?, .done?: return .done(candidates)
        default: return .waiting
        }
    }

    static func images(_ progress: ClutterProgress?) -> GlintStageState {
        let candidates = progress?.imageCandidates ?? 0
        switch progress?.phase {
        case .comparingImages?:
            return .active(L("사진 \(candidates.formatted())장 중 \((progress?.imagesCompared ?? 0).formatted())장", "\((progress?.imagesCompared ?? 0).formatted()) of \(candidates.formatted()) photos"))
        case .done?: return .done(L("사진 \(candidates.formatted())장", "\(candidates.formatted()) photos"))
        default: return .waiting
        }
    }
}

/// 잡동사니 scanning (DESIGN.md §10.9): the three-arc ring sweeping on the scan clock with the files seen in its centre,
/// then the stage title, the live path (head-truncated), "nothing is deleted yet", the three stage rows and the four
/// counters (three candidate kinds and the Downloads items listed). Numbers roll as progress lands (the engine reports at most 10 times a second).
/// Bar: [파일 N개 · 3단계 중 N단계 끝남][중지 (Esc)] (drawn by the shell).
struct ClutterScanningView: View {
    @AppStorage("privacy.hidePaths") private var maskPaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    private var hidePaths: Bool { maskPaths || sharing }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.clutter
        let progress = store.progress
        let filesSeen = progress?.filesSeen ?? 0
        let roll: Animation? = a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress)
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            // The ring's own value would be a percentage the walk cannot know; it says what is known instead.
            ScanProgressRing(segments: ClutterScanStage.segments(progress),
                             diameter: GlintTheme.Size.progressRing, lineWidth: GlintTheme.Size.progressRingLine,
                             sweeping: true, indeterminateStages: ClutterScanStage.indeterminate,
                             accessibilityTitle: L("스캔 진행", "Scan progress"),
                             accessibilityValueText: L("\(ClutterScanStage.summary(progress)), 파일 \(filesSeen.formatted())개 살펴봄", "\(ClutterScanStage.summary(progress)), \(filesSeen.formatted()) files reviewed")) {
                VStack(spacing: 4) {
                    // Latin digits only, so a seven-digit count may shrink to stay inside the ring.
                    GlintNumeral(value: filesSeen.formatted(), unit: L("개", " items"), size: .ring)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: GlintTheme.Size.progressRing - ClutterLayout.scanNumeralInset)
                        .animation(roll, value: filesSeen)
                    Text(L("살펴본 파일", "Files reviewed")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    // Secondary ink: the ring has no surface behind its centre, so this sits on the vivid sky (§3.2).
                    Text(L("\(min(ClutterScanStage.stagesDone(progress) + 1, ClutterScanStage.count)) / \(ClutterScanStage.count)단계", "Step \(min(ClutterScanStage.stagesDone(progress) + 1, ClutterScanStage.count)) of \(ClutterScanStage.count)"))
                        .font(GlintTheme.Typography.numeralInline)
                        .foregroundStyle(p.textSecondary)
                        .contentTransition(.numericText())
                        .animation(roll, value: progress?.phase)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                // The secondary eyebrow: this column sits on the vivid sky outside the quiet zone, where accentText is
                // below contrast (§3.2).
                GlintEyebrow(ko: L("잡동사니", "Clutter"), en: "scanning")
                if let value = progress {
                    Text(L("큰 파일 \(value.largeFound)개 · 오래된 파일 \(value.oldFound)개 · 중복 후보 \(value.duplicateCandidates)개",
                           "Large \(value.largeFound) · Old \(value.oldFound) · Possible duplicates \(value.duplicateCandidates)"))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Text(store.lastScanFocused && (progress == nil || progress?.phase == .walking) ? L("주요 폴더를 살펴보는 중", "Checking common folders") : ClutterScanStage.title(progress))
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .padding(.top, GlintTheme.Space.s)
                    .contentTransition(.opacity)
                    .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: progress?.phase)
                Text(store.walkLabel + (store.estimatedWalkSeconds != nil ? store.liveRate.map { " · " + $0 } ?? "" : ""))
                    .font(.callout.monospacedDigit()).foregroundStyle(p.textSecondary)
                Text(hidePaths ? L("경로 가림", "Hidden path") : progress?.currentPath.map(Self.tilde) ?? " ")
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.top, GlintTheme.Space.s)
                    .accessibilityLabel(L("지금 살펴보는 위치", "Current location"))
                    .accessibilityValue(hidePaths ? L("경로 가림", "Hidden path") : progress?.currentPath ?? "")
                Text(L("아직 아무것도 지우지 않아요. 다 찾은 다음 보여 드릴게요.", "Nothing has been deleted. Results will appear after the scan."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .padding(.top, GlintTheme.Space.m)
                VStack(spacing: 0) {
                    ScanStageRow(title: L("파일 살펴보기", "Review files"), state: ClutterScanStage.walk(progress),
                                 activeWord: ClutterScanStage.walkWord)
                    GlintHairline()
                    ScanStageRow(title: L("중복 확인", "Checking duplicates"), state: ClutterScanStage.hash(progress),
                                 activeWord: ClutterScanStage.hashWord)
                    GlintHairline()
                    ScanStageRow(title: L("비슷한 사진 비교", "Compare similar photos"), state: ClutterScanStage.images(progress),
                                 activeWord: ClutterScanStage.imageWord)
                }
                .padding(.horizontal, GlintTheme.Space.l)
                .padding(.vertical, GlintTheme.Space.xs)
                .glintPanel()
                .padding(.top, GlintTheme.Space.xl)
                // Four across while every label fits whole (each keeps its own width); two by two otherwise (the
                // 900 pt window's narrower column), never a cut label.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: GlintTheme.Space.m) {
                        counter(L("큰 파일 후보", "Large file candidates"), progress?.largeFound ?? 0)
                        counter(L("오래된 파일 후보", "Old file candidates"), progress?.oldFound ?? 0)
                        counter(L("중복 후보", "Potential duplicates"), progress?.duplicateCandidates ?? 0)
                        counter(L("다운로드", "Downloads"), progress?.downloadsFound ?? 0)
                    }
                    Grid(alignment: .topLeading, horizontalSpacing: GlintTheme.Space.m, verticalSpacing: GlintTheme.Space.m) {
                        GridRow {
                            counter(L("큰 파일 후보", "Large file candidates"), progress?.largeFound ?? 0)
                            counter(L("오래된 파일 후보", "Old file candidates"), progress?.oldFound ?? 0)
                        }
                        GridRow {
                            counter(L("중복 후보", "Potential duplicates"), progress?.duplicateCandidates ?? 0)
                            counter(L("다운로드", "Downloads"), progress?.downloadsFound ?? 0)
                        }
                    }
                }
                .animation(roll, value: progress)
                .padding(.horizontal, GlintTheme.Space.xl)
                .padding(.vertical, GlintTheme.Space.l)
                .glintPanel()
                .padding(.top, GlintTheme.Space.gridGap)
            }
            .frame(minWidth: ClutterLayout.scanColumnMin, maxWidth: ClutterLayout.scanColumn, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }

    private func counter(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.formatted())
                .font(GlintTheme.Typography.numeralTile)
                .tracking(GlintTheme.Typography.tileTracking)
                .foregroundStyle(p.textPrimary)
                .contentTransition(.numericText())
            Text(title).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary).lineLimit(1)
                .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(L("\(value)개", "\(value)"))
    }

    /// Shows the home folder as ~ in the live path (the user's own name adds nothing).
    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        if let range = path.range(of: #"^/Users/[^/]+"#, options: .regularExpression) {
            return "~" + path[range.upperBound...]
        }
        return path
    }
}
