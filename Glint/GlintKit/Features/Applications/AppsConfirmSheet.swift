import GlintCore
import SwiftUI

/// What a removal will do, from the dry-run plan (DESIGN.md §10.12): apps to quit, launch jobs to stop, items for the
/// privileged route (Finder asks for the admin password, or skipped without a route), items to the Trash (count and
/// size), receipts to forget, and the rows the safety rules refused, each with its reason. Esc cancels; Return confirms,
/// except when part of the plan is deleted for good ("옮기고 N개 영구 삭제"): the confirm is then the red destructive
/// button with no default (§10.12, GlintConfirmSheet(destructive:)). Nothing runs before the confirm.
struct AppsConfirmSheet: View {
    let pending: AppsPendingPlan
    var cancel: () -> Void
    var confirm: () -> Void
    @Environment(\.glintPalette) private var p

    var body: some View {
        switch pending.kind {
        case .uninstall(let plan, let forceQuit):
            uninstallSheet(plan, forceQuit: forceQuit)
        case .installers(let plan):
            installerSheet(plan)
        }
    }

    // MARK: Uninstall / reset / leftovers

    private func uninstallSheet(_ plan: UninstallPlan, forceQuit: Bool) -> some View {
        let empty = plan.userDisposal.items.isEmpty && plan.privileged.isEmpty && plan.receiptsToForget.isEmpty
        let permanent = plan.userDisposal.items.filter(Self.isPermanent)
        let trashed = plan.userDisposal.items.filter { !Self.isPermanent($0) }
        let privilegedBytes = plan.privileged.reduce(0) { $0 + $1.candidate.allocatedBytes }
        let rowCount = (plan.toQuit.isEmpty ? 0 : 1) + (plan.bootouts.isEmpty ? 0 : 1) + (plan.privileged.isEmpty ? 0 : 1)
            + (trashed.isEmpty ? 0 : 1) + (permanent.isEmpty ? 0 : 1) + (plan.receiptsToForget.isEmpty ? 0 : 1)
            + (plan.loginItems.isEmpty ? 0 : 1) + plan.userDisposal.refused.count
        return GlintConfirmSheet(title: empty ? L("옮길 수 있는 항목이 없어요", "No eligible items") : Self.title(plan, forceQuit: forceQuit),
                                 message: Self.message(plan, forceQuit: forceQuit, empty: empty),
                                 confirmTitle: Self.confirmTitle(plan, forceQuit: forceQuit, empty: empty),
                                 destructive: Self.isDestructive(plan.userDisposal.items, empty: empty),
                                 cancel: cancel,
                                 confirm: { empty ? cancel() : confirm() }) {
            ScrollView {
                VStack(spacing: 0) {
                    if !plan.toQuit.isEmpty {
                        GlintConfirmRow(symbol: "power", title: forceQuit ? L("강제 종료", "Force Quit") : L("앱 종료", "Quit app"),
                                   detail: plan.toQuit.map(\.name).joined(separator: ", ") + (forceQuit ? L(" · 저장 안 한 내용은 사라져요", " · Unsaved changes will be lost") : L(" · 실행 중이라 먼저 종료해요", " · Quit this running app first")),
                                   value: L("\(AppsCopy.count(plan.toQuit.count))개", "\(AppsCopy.count(plan.toQuit.count))"), metrics: AppsMetrics.confirmRow)
                    }
                    if !plan.bootouts.isEmpty {
                        divider()
                        GlintConfirmRow(symbol: "power.circle", title: L("시작 항목 해제", "Unregister startup items"),
                                   detail: L("백그라운드 작업 \(AppsCopy.count(plan.bootouts.count))개를 먼저 멈춰요", "Stop \(AppsCopy.count(plan.bootouts.count)) background tasks first"),
                                   value: L("\(AppsCopy.count(plan.bootouts.count))개", "\(AppsCopy.count(plan.bootouts.count))"), metrics: AppsMetrics.confirmRow)
                    }
                    if !plan.privileged.isEmpty {
                        divider()
                        GlintConfirmRow(symbol: "lock.shield", title: L("관리자 항목", "Admin items"),
                                   detail: L("항목 \(AppsCopy.count(plan.privileged.count))개 · ", "\(AppsCopy.count(plan.privileged.count)) items · ")
                                       + AppsCopy.privilegedRouteNote(plan.privilegedRoute),
                                   value: AppsCopy.bytes(privilegedBytes), metrics: AppsMetrics.confirmRow)
                    }
                    if !trashed.isEmpty {
                        divider()
                        GlintConfirmRow(symbol: "trash", title: L("휴지통으로 옮김", "Move to Trash"),
                                   detail: L("항목 \(AppsCopy.count(trashed.count))개 · 휴지통에서 되돌릴 수 있어요", "\(AppsCopy.count(trashed.count)) items · Restorable from Trash"),
                                   value: AppsCopy.bytes(trashed.reduce(0) { $0 + $1.candidate.allocatedBytes }), metrics: AppsMetrics.confirmRow)
                    }
                    if !permanent.isEmpty {
                        divider()
                        GlintConfirmRow(symbol: "xmark.bin", title: L("바로 지움", "Delete permanently"),
                                   detail: L("항목 \(AppsCopy.count(permanent.count))개 · 휴지통을 거치지 않아 되돌릴 수 없어요", "\(AppsCopy.count(permanent.count)) items · Bypass Trash · Cannot be undone"),
                                   value: AppsCopy.bytes(permanent.reduce(0) { $0 + $1.candidate.allocatedBytes }), metrics: AppsMetrics.confirmRow)
                    }
                    if !plan.loginItems.isEmpty {
                        let row = AppsCopy.loginItemsRow(plan.loginItems.count)
                        divider()
                        GlintConfirmRow(symbol: "rectangle.portrait.and.arrow.right", title: row.title, detail: row.detail,
                                        value: row.value, metrics: AppsMetrics.confirmRow)
                    }
                    if !plan.receiptsToForget.isEmpty {
                        divider()
                        GlintConfirmRow(symbol: "list.bullet.rectangle", title: L("설치 기록 정리", "Clear receipts"),
                                   detail: L("패키지 기록 \(AppsCopy.count(plan.receiptsToForget.count))개 · 관리자 권한이 없으면 남겨요", "\(AppsCopy.count(plan.receiptsToForget.count)) package receipts · Kept without admin access"),
                                   value: L("\(AppsCopy.count(plan.receiptsToForget.count))개", "\(AppsCopy.count(plan.receiptsToForget.count))"), metrics: AppsMetrics.confirmRow)
                    }
                    ForEach(plan.userDisposal.refused, id: \.candidateID) { refused in
                        divider()
                        refusedRow(refused)
                    }
                }
            }
            .frame(height: min(CGFloat(max(rowCount, 1)) * 57, 300))
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    static func title(_ plan: UninstallPlan, forceQuit: Bool) -> String {
        let names = plan.selections.map { ApplicationsStore.subjectName($0.subject) }
        switch plan.mode {
        case .uninstall:
            if forceQuit, let name = names.first, names.count == 1 { return L("\(name) 앱을 강제 종료하고 삭제할까요?", "Force quit and remove \(name)?") }
            return names.count == 1 ? L("\(names[0]) 앱을 삭제할까요?", "Remove \(names[0])?") : L("앱 \(names.count)개를 삭제할까요?", "Remove \(names.count) apps?")
        case .reset:
            if forceQuit, let name = names.first, names.count == 1 { return L("\(name) 앱을 강제 종료하고 초기화할까요?", "Force quit and reset \(name)?") }
            return names.count == 1 ? L("\(names[0]) 앱을 초기화할까요?", "Reset \(names[0])?") : L("앱 \(names.count)개를 초기화할까요?", "Reset \(names.count) apps?")
        case .leftovers:
            return names.count == 1 ? L("\(names[0]) 잔여 파일을 옮길까요?", "Move leftovers from \(names[0])?") : L("잔여 파일 \(names.count)그룹을 옮길까요?", "Move \(names.count) groups of leftovers?")
        }
    }

    /// An item the engine deletes for good, without the Trash: any planned `.removePermanently`. As wired today no
    /// production plan has one: the live Uninstaller plans every uninstall item for the Trash (`regenerableDisposal`
    /// defaults to `.moveToTrash` and no production call site changes it), and the fake one asks for permanent removal
    /// of regenerable kinds but plans with DisposalSettings() (alwaysTrash on), which sends them back to the Trash.
    /// Tests that edit a plan reach it. The wording says "without the Trash", not why, so it stays true for any cause.
    /// Every mode's sheet (uninstall, reset, leftovers, installers) reads its permanence wording from this, so none
    /// promises what the plan does not do.
    static func isPermanent(_ item: PlannedDisposal) -> Bool {
        if case .removePermanently = item.method { true } else { false }
    }

    static func permanentCount(_ items: [PlannedDisposal]) -> Int { items.filter(isPermanent).count }
    static func permanentCount(_ plan: UninstallPlan) -> Int { permanentCount(plan.userDisposal.items) }

    /// The confirm cannot be undone in part: the sheet's button turns red with the destructive role and stops being
    /// the Return default. An empty plan's "닫기" never is.
    static func isDestructive(_ items: [PlannedDisposal], empty: Bool) -> Bool {
        !empty && permanentCount(items) > 0
    }

    /// The confirm button says what happens (DESIGN.md §10.12), including the part that cannot be undone: a force
    /// quit and a permanent part both show on it.
    static func confirmTitle(_ plan: UninstallPlan, forceQuit: Bool, empty: Bool) -> String {
        if empty { return L("닫기", "Close") }
        let permanent = permanentCount(plan)
        if forceQuit {
            return permanent > 0 ? L("강제 종료 · 옮기고 \(AppsCopy.count(permanent))개 영구 삭제", "Force Quit, Move and Delete \(AppsCopy.count(permanent)) Permanently") : L("강제 종료하고 옮기기", "Force Quit and Move")
        }
        return moveTitle(permanent: permanent)
    }

    private static func moveTitle(permanent: Int) -> String {
        permanent > 0 ? L("옮기고 \(AppsCopy.count(permanent))개 영구 삭제", "Move and Delete \(AppsCopy.count(permanent)) Permanently") : L("휴지통으로 옮기기", "Move to Trash")
    }

    /// The permanence sentence of every mode: only when nothing is deleted for good may it say so.
    private static func permanenceSentence(_ permanent: Int) -> String {
        permanent > 0
            ? L("\(AppsCopy.count(permanent))개는 휴지통을 거치지 않고 바로 지워져 되돌릴 수 없어요.", "\(AppsCopy.count(permanent)) items bypass Trash and cannot be restored.")
            : L("영구 삭제하지 않아요.", "No permanent deletion.")
    }

    static func message(_ plan: UninstallPlan, forceQuit: Bool, empty: Bool) -> String {
        if empty {
            return L("고른 항목이 모두 보호되어 있거나 옮길 수 없는 상태예요. 아래 이유를 확인해 주세요.", "All selected items are protected or ineligible. See details below.")
        }
        let count = plan.userDisposal.items.count + plan.privileged.count
        let bytes = AppsCopy.bytes(plan.estimatedBytes)
        let permanent = permanentCount(plan)
        let permanence = permanenceSentence(permanent)
        var lines: [String]
        switch plan.mode {
        case .uninstall:
            let apps = plan.selections.count
            lines = [L("앱 \(AppsCopy.count(apps))개와 고른 관련 파일, 모두 \(AppsCopy.count(count))개 항목 \(bytes)를 휴지통으로 옮겨요. \(permanence) 휴지통을 비우기 전까지 Finder에서 ‘되돌려 놓기’로 \(permanent > 0 ? "옮긴 것을" : "앱 전체를") 되돌릴 수 있어요.", "Move \(AppsCopy.count(apps)) apps and selected files (\(AppsCopy.count(count)) items, \(bytes)) to Trash. \(permanence) Use Put Back in Finder to restore \(permanent > 0 ? "moved items" : "entire apps") before emptying Trash.")]
        case .reset:
            lines = [L("앱은 그대로 두고 설정과 데이터 \(AppsCopy.count(count))개, \(bytes)를 휴지통으로 옮겨요. 다음에 열면 처음 설치한 상태로 시작해요.", "Keep the app and move \(AppsCopy.count(count)) settings and data items (\(bytes)) to Trash. The app starts fresh next time.")]
            if permanent > 0 { lines.append(permanence) }
        case .leftovers:
            lines = [L("지운 앱이 남긴 파일 \(AppsCopy.count(count))개, \(bytes)를 휴지통으로 옮겨요. 휴지통을 비우기 전까지 되돌릴 수 있어요.", "Move \(AppsCopy.count(count)) leftover files (\(bytes)) to Trash. Restore before emptying Trash.")]
            if permanent > 0 { lines.append(permanence) }
        }
        if forceQuit { lines.append(L("저장하지 않은 내용은 사라질 수 있어요.", "Unsaved changes may be lost.")) }
        if !plan.userDisposal.refused.isEmpty {
            lines.append(L("보호되거나 옮길 수 없는 \(AppsCopy.count(plan.userDisposal.refused.count))개는 그대로 둬요.", "\(AppsCopy.count(plan.userDisposal.refused.count)) protected or ineligible items will stay in place."))
        }
        return lines.joined(separator: " ")
    }

    // MARK: Installers

    private func installerSheet(_ plan: DisposalPlan) -> some View {
        let empty = plan.items.isEmpty
        return GlintConfirmSheet(title: empty ? L("옮길 수 있는 파일이 없어요", "No eligible files") : L("설치 파일 \(AppsCopy.count(plan.items.count))개를 옮길까요?", "Move \(AppsCopy.count(plan.items.count)) installers?"),
                                 message: Self.installerMessage(plan, empty: empty),
                                 confirmTitle: Self.installerConfirmTitle(plan, empty: empty),
                                 destructive: Self.isDestructive(plan.items, empty: empty),
                                 cancel: cancel,
                                 confirm: { empty ? cancel() : confirm() }) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(plan.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { divider() }
                        GlintConfirmRow(symbol: Self.isPermanent(item) ? "xmark.bin" : "shippingbox", title: item.candidate.name,
                                        detail: AppsCopy.tilde(item.candidate.path), value: AppsCopy.bytes(item.candidate.allocatedBytes),
                                        detailStyle: .path, metrics: AppsMetrics.confirmRow)
                    }
                    ForEach(plan.refused, id: \.candidateID) { refused in
                        divider()
                        refusedRow(refused)
                    }
                }
            }
            .frame(height: min(CGFloat(max(plan.items.count + plan.refused.count, 1)) * 57, 300))
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// The installers sheet follows the same permanence rule as the others (no unconditional "영구 삭제하지 않아요").
    static func installerMessage(_ plan: DisposalPlan, empty: Bool) -> String {
        if empty { return L("고른 파일이 모두 옮길 수 없는 상태예요. 아래 이유를 확인해 주세요.", "Selected files cannot be moved. See details below.") }
        let permanent = permanentCount(plan.items)
        return L("고른 설치 파일 \(AppsCopy.count(plan.items.count))개, \(AppsCopy.bytes(plan.estimatedBytes))를 휴지통으로 옮겨요. ", "Move \(AppsCopy.count(plan.items.count)) selected installers (\(AppsCopy.bytes(plan.estimatedBytes))) to Trash. ")
            + permanenceSentence(permanent)
            + L(" 휴지통을 비우기 전까지 Finder에서 \(permanent > 0 ? "옮긴 것을 " : "")되돌릴 수 있어요.", " Restore moved items in Finder before emptying Trash.")
    }

    static func installerConfirmTitle(_ plan: DisposalPlan, empty: Bool) -> String {
        empty ? L("닫기", "Close") : moveTitle(permanent: permanentCount(plan.items))
    }

    // MARK: Rows

    private func divider() -> some View {
        GlintHairline(leadingInset: AppsMetrics.confirmRow.textLeading)
    }

    private func refusedRow(_ item: RefusedItem) -> some View {
        HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "lock.fill")
                .font(GlintTheme.Typography.glyphRow)
                .foregroundStyle(p.textSecondary)
                .frame(width: AppsMetrics.sheetGlyphColumn)
            VStack(alignment: .leading, spacing: 2) {
                Text((item.path as NSString).lastPathComponent)
                    .font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Text(AppsCopy.refusal(item.refusal))
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: GlintTheme.Space.s)
            GlintBadge(text: L("옮기지 않음", "Not moved"))
        }
        .padding(.horizontal, AppsMetrics.sheetRowInset)
        .frame(height: AppsMetrics.sheetRowHeight)
        .accessibilityElement(children: .combine)
    }
}
