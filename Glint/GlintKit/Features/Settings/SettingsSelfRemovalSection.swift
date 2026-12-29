import GlintCore
import SwiftUI

/// 설정 › 일반, last section: "Glint 제거". The option (on by default) and one button that makes the plan; the sheet
/// shows the plan, then the run, then what stayed when something failed. Every action is a SelfRemovalStore method.
struct SettingsSelfRemovalSection: View {
    @Bindable var store: SelfRemovalStore
    /// Another module's run is in progress: removing Glint under it waits.
    let isBusy: Bool

    var body: some View {
        Section {
            Toggle(isOn: $store.removeSettingsAndHistory) {
                Text(SettingsSelfRemovalCopy.optionTitle)
                Text(SettingsSelfRemovalCopy.optionDetail)
            }
            .disabled(store.phase != .idle)
            HStack(spacing: GlintTheme.Space.s) {
                Spacer()
                if store.phase == .planning {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(L("확인하는 중", "Checking"))
                }
                Button(SettingsSelfRemovalCopy.button, role: .destructive) { Task { await store.prepare() } }
                    .disabled(isBusy || store.phase != .idle)
            }
        } header: {
            Text(SettingsSelfRemovalCopy.header)
        } footer: {
            Text(isBusy ? SettingsSelfRemovalCopy.busyFooter : SettingsSelfRemovalCopy.footer)
        }
        .sheet(isPresented: Binding(get: { store.isSheetPresented }, set: { shown in
            if !shown { store.phase == .done ? store.dismiss() : store.cancel() }
        })) {
            SettingsSelfRemovalSheet(store: store, isBusy: isBusy)
                .interactiveDismissDisabled(store.phase == .running)
        }
    }
}
