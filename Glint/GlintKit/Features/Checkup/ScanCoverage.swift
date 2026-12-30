import SwiftUI
import GlintCore

struct ScanCoverage: Equatable {
    var access = 0
    var other = 0
    var requiresDiskAccess = false
    var partial: Bool { access + other > 0 }

    mutating func add(_ issues: ScanIssues, root: RootAccess = .readable) {
        let denied = issues.needsFullDiskAccess + issues.permissionDenied
        access += max(denied, root == .tccDenied || root == .posixDenied ? 1 : 0)
        other += max(issues.other, root == .unreadable ? 1 : 0)
        if issues.needsFullDiskAccess > 0 || root == .tccDenied { requiresDiskAccess = true }
    }
}

struct CoverageNotice: View {
    @Environment(AppModel.self) private var model
    let coverage: ScanCoverage
    var body: some View {
        if coverage.partial {
            HStack(spacing: 10) {
                Image(systemName: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("확인한 범위의 결과입니다", "Results cover accessible locations only")).bold()
                    Text(L("접근 제한 \(coverage.access)건 · 읽기 오류 \(coverage.other)건. 권한을 변경하면 다시 검사하세요.",
                           "\(coverage.access) access issues · \(coverage.other) read errors. Rescan after changing permissions."))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if coverage.requiresDiskAccess {
                    Button(L("권한 설정", "Disk access")) { Task { _ = await model.settings.openFullDiskAccessSettings() } }
                }
            }.font(.callout).padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 22)
        }
    }
}
