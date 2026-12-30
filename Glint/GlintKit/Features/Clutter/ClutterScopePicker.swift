import SwiftUI

/// Shared across Checkup and Clutter for this session. Full coverage is always the default.
struct ClutterScopePicker: View {
    @Bindable var store: ClutterStore
    @Environment(\.glintPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(L("잡동사니 검사 범위", "Clutter scope"), selection: $store.focusCommonFolders) {
                Text(L("전체 검사", "Full scan")).tag(false)
                Text(L("빠른 검사", "Quick scan")).tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 195)
            .disabled(store.phase == .scanning)
            Toggle(L("개발 빌드 폴더 제외", "Skip build folders"), isOn: $store.skipBuildFolders)
                .toggleStyle(.checkbox).font(.caption)
                .help("node_modules, .build, DerivedData, .gradle, .next, Pods, .venv")
                .disabled(store.phase == .scanning)
            Text(store.focusCommonFolders
                ? L("잡동사니 · 홈 직속 파일과 주요 폴더 6곳", "Clutter · Top-level files and 6 folders")
                : L("잡동사니 · 홈 폴더 전체", "Clutter · Entire home folder"))
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help(L("빠른 검사는 홈 바로 아래의 파일과 데스크탑, 문서, 다운로드, 동영상, 음악, 사진 폴더를 검사합니다. 그 외 폴더는 전체 검사에서 확인하세요.",
                "Quick scan checks files directly in Home, plus Desktop, Documents, Downloads, Movies, Music and Pictures. Choose Full scan for other folders."))
    }
}
