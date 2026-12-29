import GlintCore
import SwiftUI

/// The Glint 제거 sheet. Confirming: the plan as GlintConfirmSheet(destructive:) rows (each location with its size, the
/// helper, the keys, the notices, what stays, the quit), its VoiceOver hint saying what can be undone. Running: the
/// current step (GlintProgressSheet). Done: what stayed (the app keeps running), the quitting line when the engine asked
/// to quit, or what was done when the run stopped before that.
struct SettingsSelfRemovalSheet: View {
    let store: SelfRemovalStore
    /// Another run is in progress: confirming does nothing (the store refuses) and the message says to wait.
    let isBusy: Bool

    private static let maxListHeight: CGFloat = 320

    /// The confirm button's VoiceOver hint: what this plan can and cannot undo (the message's last sentence too).
    static func destructiveHint(for plan: SelfRemovalPlan) -> String { SettingsSelfRemovalCopy.confirmHint(plan) }

    var body: some View {
        switch store.phase {
        case .running:
            GlintProgressSheet(title: SettingsSelfRemovalCopy.runningTitle, value: Double(store.finishedSteps),
                               total: Double(SelfRemovalStep.allCases.count),
                               detail: SettingsSelfRemovalCopy.step(store.currentStep))
        case .done:
            doneSheet
        default:
            if let plan = store.plan {
                let message = SettingsSelfRemovalCopy.confirmMessage(plan)
                GlintConfirmSheet(title: SettingsSelfRemovalCopy.confirmTitle,
                                  message: isBusy ? message + " " + SettingsSelfRemovalCopy.busyFooter : message,
                                  confirmTitle: SettingsSelfRemovalCopy.confirmButton, destructive: true,
                                  destructiveHint: Self.destructiveHint(for: plan), confirmDisabled: isBusy, cancel: store.cancel, confirm: { Task { await store.confirm(isBusy: isBusy) } }) {
                    ScrollView { VStack(spacing: 0) { SettingsSelfRemovalPlanRows(plan: plan) } }
                        .frame(maxHeight: Self.maxListHeight)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var doneSheet: some View {
        let remaining = store.remaining
        switch store.ending {
        case .quitting:
            GlintConfirmSheet(title: SettingsSelfRemovalCopy.quittingTitle, message: SettingsSelfRemovalCopy.quittingMessage,
                              confirmTitle: SettingsSelfRemovalCopy.close, dismissOnly: true, cancel: store.dismiss) {
                GlintConfirmRow(symbol: "power", title: SettingsSelfRemovalCopy.quitRow)
            }
        case .interrupted, nil:
            GlintConfirmSheet(title: SettingsSelfRemovalCopy.interruptedTitle, message: SettingsSelfRemovalCopy.interruptedMessage,
                              confirmTitle: SettingsSelfRemovalCopy.close, dismissOnly: true, cancel: store.dismiss) {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(store.completed) { result in
                            GlintConfirmRow(symbol: "checkmark.circle", title: SettingsSelfRemovalCopy.subject(result.subject),
                                            detail: result.path.isEmpty ? nil : SettingsSelfRemovalCopy.path(result.path))
                        }
                    }
                }
                .frame(maxHeight: Self.maxListHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
        case .failed:
            GlintConfirmSheet(title: SettingsSelfRemovalCopy.failedTitle, message: SettingsSelfRemovalCopy.failedMessage,
                              confirmTitle: SettingsSelfRemovalCopy.close, dismissOnly: true, cancel: store.dismiss) {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(remaining) { result in
                            GlintConfirmRow(symbol: "exclamationmark.circle", title: SettingsSelfRemovalCopy.subject(result.subject),
                                            detail: Self.failureDetail(result))
                        }
                    }
                }
                .frame(maxHeight: Self.maxListHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func failureDetail(_ result: SelfRemovalResult) -> String? {
        guard case .failed(let failure) = result.outcome else { return nil }
        let reason = SettingsSelfRemovalCopy.failure(failure)
        return result.path.isEmpty ? reason : SettingsSelfRemovalCopy.path(result.path) + " · " + reason
    }
}

/// The plan, one GlintConfirmRow per thing the run does, in the run's order.
struct SettingsSelfRemovalPlanRows: View {
    let plan: SelfRemovalPlan

    var body: some View {
        if plan.unregistersHelper {
            GlintConfirmRow(symbol: "lock.shield", title: SettingsSelfRemovalCopy.helperRow,
                            detail: SettingsSelfRemovalCopy.irreversible)
        }
        if !plan.assistantKeys.isEmpty {
            GlintConfirmRow(symbol: "key", title: SettingsSelfRemovalCopy.keys(plan.assistantKeys),
                            detail: SettingsSelfRemovalCopy.keyNames(plan.assistantKeys) + " · " + SettingsSelfRemovalCopy.irreversible)
        }
        GlintConfirmRow(symbol: "bell.slash", title: SettingsSelfRemovalCopy.noticesRow)
        ForEach(plan.dataItems) { item in itemRow(item) }
        ForEach(refusedKinds, id: \.self) { kind in
            GlintConfirmRow(symbol: "exclamationmark.circle", title: SettingsSelfRemovalCopy.name(kind),
                            detail: plan.refusals[kind].map(SettingsSelfRemovalCopy.refusal))
        }
        if !plan.keptItems.isEmpty {
            GlintConfirmRow(symbol: "archivebox", title: SettingsSelfRemovalCopy.keptRow(plan.keptItems.count),
                            detail: SettingsSelfRemovalCopy.keptDetail,
                            value: SettingsSelfRemovalCopy.size(of: plan.keptItems))
        }
        if let bundle = plan.appBundle {
            itemRow(bundle)
        } else if let skip = plan.bundleSkip {
            GlintConfirmRow(symbol: "app.dashed", title: SettingsSelfRemovalCopy.bundleKept, detail: SettingsSelfRemovalCopy.skip(skip))
        }
        GlintConfirmRow(symbol: "power", title: SettingsSelfRemovalCopy.quitRow)
    }

    private var refusedKinds: [SelfRemovalItemKind] {
        SelfRemovalItemKind.allCases.filter { plan.refusals[$0] != nil }
    }

    private func itemRow(_ item: SelfRemovalItem) -> some View {
        GlintConfirmRow(symbol: item.kind == .appBundle ? "app" : "trash", title: SettingsSelfRemovalCopy.name(item.kind),
                        detail: SettingsSelfRemovalCopy.path(item.path), value: SettingsSelfRemovalCopy.size(item))
    }
}
