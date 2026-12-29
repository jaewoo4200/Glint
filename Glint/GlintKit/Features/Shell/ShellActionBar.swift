// GlintFeatures · ShellActionBar: the one floating action bar (DESIGN.md §4.4, §10.10), owned by the shell.
//
// Modules do not draw bars. Each describes what the bar should say and offer right now as a `ShellBarState`, a pure
// function of its store (see `ShellBarState.checkup(_:)` and friends in the module folders), and the shell renders
// exactly one `GlintActionBar` outside the module switch. That is what lets the summary / secondary / primary pills
// morph in place: between a module's own phases and across modules, inside one GlassEffectContainer and one Namespace.
import GlintCore
import SwiftUI

struct ShellBarState {
    var lead: String
    var tail: String?
    /// Re-evaluated once a second while set (remaining time, "n단계 끝남"): the bar hosts the clock, not the module.
    var live: ((Date) -> (lead: String, tail: String?))?
    /// The pills. Each GlintBarAction carries its own key (`shortcut`: Esc for 중지, Return for 완료, ⌘⌫ for a Trash
    /// primary), `isEnabled` (that pill alone drawn disabled) and `isBusy` (a dry run in flight: spinner, presses
    /// ignored); GlintActionBar draws all three and its amount rolls by itself.
    var secondary: GlintBarAction?
    var primary: GlintBarAction?
    /// The whole bar is inert (a run that cannot stop half way). Prefer `isEnabled` on the one pill that is off.
    var isDisabled = false
    /// Whose live summary this is (module and stage, stamped by `current(_:)`): two modules' scans share the same pills
    /// and a ticking text, and switching between them must still morph the bar to the new summary's width.
    var liveID: String?

    init(lead: String, tail: String? = nil, live: ((Date) -> (lead: String, tail: String?))? = nil,
         secondary: GlintBarAction? = nil, primary: GlintBarAction? = nil, isDisabled: Bool = false) {
        self.lead = lead
        self.tail = tail
        self.live = live
        self.secondary = secondary
        self.primary = primary
        self.isDisabled = isDisabled
    }

    /// Everything that changes what the bar shows; the morph animation is keyed on it. A live summary counts as one
    /// state per module and stage (`liveID`): its text ticks inside the capsule without re-morphing the bar, and a
    /// switch to another module's scan still morphs.
    var morphKey: String {
        let text = live == nil ? "\(lead)|\(tail ?? "")" : "live:\(liveID ?? "")"
        return [text, secondary.map(Self.key) ?? "", primary.map(Self.key) ?? "", isDisabled ? "off" : "on"].joined(separator: "|")
    }

    private static func key(_ a: GlintBarAction) -> String { a.morphKey }

    /// The highlighted module's bar, or nil on screens that have the hero instead (idle).
    static func current(_ model: AppModel) -> ShellBarState? {
        let module = model.selectedModule
        let described: ShellBarState? = switch module {
        case .checkup: checkup(model)
        case .cleanup: cleanup(model)
        case .applications: apps(model)
        case .clutter: clutter(model)
        case .spaceMap: spaceMap(model)
        case .performance: performance(model)
        }
        guard var state = described else { return nil }
        let stage = model.stage(of: module)
        if state.live != nil { state.liveID = "\(module.rawValue).\(stage)" }
        if model.disposalLocked, module.disposes, stage == .results { state.lockRun() }
        return state
    }

    /// What the summary says while the ignore list cannot be read (the run pill is off meanwhile).
    static let lockedTail = L("무시 목록을 읽지 못했어요 · 설정에서 초기화", "Ignore List unreadable · Reset in Settings")

    /// The ignore list cannot be read: DisposalEngine would refuse the whole plan, so the run pill stays in place but
    /// off (no dry run, no sheet), and the summary says why and where to fix it. A "완료" primary (an empty result's way
    /// out) only leaves the screen, so it stays on.
    mutating func lockRun() {
        guard let run = primary, run.title != L("완료", "Done") else { return }
        primary = GlintBarAction(title: run.title, amount: run.amount, symbol: run.symbol, shortcut: run.shortcut,
                                 isEnabled: false)
        tail = Self.lockedTail
    }
}

/// Drawn once by the shell at the bottom of the detail column. Everything inside it is the in-bar glass morph. The bar
/// itself comes and goes without anything laid over its glass (DESIGN.md §17.1.3: no scale, no opacity, which leave
/// the system glass layer behind as a grey crescent): it rises from under the window's bottom edge and sinks back
/// under it, so it never pops in or out mid-air. Reduce Motion: it is simply there or gone. Reduce Transparency draws
/// one opaque capsule, which may fade and scale like any opaque surface (§17.3 RT).
struct ShellActionBar: View {
    let namespace: Namespace.ID
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a

    var body: some View {
        let state = ShellBarState.current(model)
        ZStack(alignment: .bottom) {
            if let state {
                GlintActionBar(secondary: state.secondary, primary: state.primary, namespace: namespace) {
                    ShellBarSummary(state: state)
                }
                .disabled(state.isDisabled)
                .fixedSize()
                .transition(Self.transition(reduceTransparency: a.reduceTransparency, reduceMotion: a.reduceMotion))
            }
        }
        .padding(.bottom, Self.bottomInset)
        .animation(GlintTheme.Motion.morph(reduceMotion: a.reduceMotion), value: state?.morphKey)
    }

    private static let bottomInset = GlintTheme.Space.xxl

    /// Far enough to put the whole bar, and the shadow under its glass, below the detail column's bottom edge.
    static let hiddenOffset = GlintTheme.Size.barHeight + bottomInset + 16

    static func transition(reduceTransparency: Bool, reduceMotion: Bool) -> AnyTransition {
        if reduceTransparency {
            return reduceMotion ? .opacity
                : .opacity.combined(with: .offset(y: 12)).combined(with: .scale(scale: 0.96, anchor: .bottom))
        }
        return reduceMotion ? .identity : .offset(y: hiddenOffset)
    }
}

/// The summary capsule's content. A live state (remaining time, "n단계 끝남") re-reads its text once a second on the
/// scan clock (wall-clock aligned, so it wakes with the backdrop drift and the ring comet). No TimelineView: every
/// schedule measured kept the display cycle awake at 120 Hz (DESIGN.md §17.5).
///
/// - The text always reads the wall clock, never the last tick's date: a live state that shows up inside a bar that
///   is already on screen (switching to a module whose scan is running, the window reopened) is right on its first
///   frame instead of starting from a stale date and rolling to the real value. The tick only re-runs the body.
/// - The tick runs while a live state shows, whether or not the window is active. The countdown is information, not
///   decoration (§17.1.5 stops the decorative clocks, the comet and the drift, in an inactive window): a user who
///   glances at the window from another app must not read a frozen "약 40초 남음". It costs one wake a second, only
///   while a module scans, and stops with the scan or the window.
struct ShellBarSummary: View {
    let state: ShellBarState
    @GlintA11yState private var a
    /// Bumped by the clock once a second; drives the roll animation and nothing else.
    @State private var tick = 0

    var body: some View {
        let isLive = state.live != nil
        Group {
            if let live = state.live {
                let text = live(Date())
                ShellBarSummaryText(lead: text.lead, tail: text.tail)
                    // The countdown rolls second by second (§7 numericText); Reduce Motion: the new value at once.
                    .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: tick)
            } else {
                ShellBarSummaryText(lead: state.lead, tail: state.tail)
            }
        }
        .task(id: isLive) {
            guard isLive else { return }
            await GlintScanClock.run(period: 1) { _ in tick &+= 1 }
        }
    }
}

/// Status only, never a control: bold numeral lead · quieter tail (DESIGN.md §4.4). Numbers roll when they change
/// inside the bar's morph transaction; under Reduce Motion they cross-fade with the bar instead of rolling.
struct ShellBarSummaryText: View {
    let lead: String
    var tail: String?
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let digits: ContentTransition = a.reduceMotion ? .opacity : .numericText()
        HStack(spacing: GlintTheme.Space.s) {
            Text(lead).font(GlintTheme.Typography.numeralInline).foregroundStyle(p.textPrimary)
                .contentTransition(digits)
            if let tail {
                Text("·").font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                Text(tail).font(GlintTheme.Typography.body).monospacedDigit().foregroundStyle(p.textSecondary)
                    .contentTransition(digits)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
