// GlintFeatures · SelfRemovalStore: 설정 › 일반 › Glint 제거, one per app (AppModel.selfRemoval).
//
// prepare() asks `Services.selfRemoval` for a plan (nothing changes) and opens the confirm sheet; confirm() runs that
// plan and follows its steps; a run with failures stays on the sheet and says what is left (Glint does not quit),
// a run without failures ends with the engine's quit request. Nothing runs without a plan the sheet showed.
import Foundation
import GlintCore
import Observation

@Observable
public final class SelfRemovalStore {
    public enum Phase: Equatable, Sendable {
        case idle
        case planning
        case confirming
        case running
        case done
    }

    /// "설정과 기록도 지우기": on by default (the brief's choice), read when the plan is made.
    public var removeSettingsAndHistory = true
    public private(set) var phase: Phase = .idle
    /// The plan the sheet shows and confirm() runs.
    public private(set) var plan: SelfRemovalPlan?
    public private(set) var currentStep: SelfRemovalStep?
    public private(set) var results: [SelfRemovalResult] = []
    public private(set) var report: SelfRemovalReport?

    @ObservationIgnored private let services: Services

    public init(services: Services) {
        self.services = services
    }

    /// The sheet is up from the plan until the user closes the report (or the app quits).
    public var isSheetPresented: Bool { phase == .confirming || phase == .running || phase == .done }
    /// What stayed: every failed result of the last run.
    public var remaining: [SelfRemovalResult] { report?.failures ?? [] }
    /// How the last run ended: quitting (nothing failed, the engine asked to quit), failed (something stayed), or
    /// interrupted (nothing failed, but the run stopped before the quit: cancelled, or no report).
    public enum Ending: Equatable, Sendable { case quitting, failed, interrupted }
    public var ending: Ending? {
        guard let report else { return nil }
        if report.hasFailures { return .failed }
        return report.quits ? .quitting : .interrupted
    }
    /// What the last run did (the interrupted sheet lists it).
    public var completed: [SelfRemovalResult] {
        (report?.results ?? []).filter { if case .done = $0.outcome { true } else { false } }
    }
    /// Moving Glint's own files: quitting waits until the report is in (AppModel.isRunningAnything).
    public var isRunning: Bool { phase == .running && report == nil }
    public var finishedSteps: Int {
        guard let currentStep, let index = SelfRemovalStep.allCases.firstIndex(of: currentStep) else { return 0 }
        return index
    }

    /// Makes the plan with the current option and opens the confirm sheet.
    public func prepare() async {
        guard phase == .idle || phase == .done else { return }
        phase = .planning
        report = nil
        results = []
        currentStep = nil
        plan = await services.selfRemoval.plan(options: SelfRemovalOptions(removeSettingsAndHistory: removeSettingsAndHistory))
        phase = .confirming
    }

    /// 취소 on the sheet: nothing ran.
    public func cancel() {
        guard phase == .confirming else { return }
        plan = nil
        phase = .idle
    }

    /// Runs the plan the sheet showed. A report without failures means the app is quitting. `isBusy`: another run is
    /// in progress (its log and history live in the folder this run moves), so nothing starts and the sheet stays.
    public func confirm(isBusy: Bool) async {
        guard phase == .confirming, let plan else { return }
        guard !isBusy else {
            Log.store.notice("self removal: not started, another run is in progress")
            return
        }
        phase = .running
        for await event in services.selfRemoval.execute(plan) {
            switch event {
            case .step(let step): currentStep = step
            case .result(let result): results.append(result)
            case .finished(let finished): report = finished
            }
        }
        if report == nil {
            Log.store.error("self removal: the run ended without a report")
            report = SelfRemovalReport(results: results, quits: false)
        }
        phase = .done
    }

    /// 닫기 on a report (one with failures: the app is still running).
    public func dismiss() {
        guard phase == .done else { return }
        plan = nil
        phase = .idle
    }
}
