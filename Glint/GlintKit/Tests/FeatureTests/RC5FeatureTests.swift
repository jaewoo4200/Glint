import Foundation
import Testing
import GlintCore
@testable import GlintFeatures

@Suite struct RC5FeatureTests {
    @Test func confidenceAndCoverage() {
        #expect(ClutterStore.forecast(files: 4000, previous: 8000, duration: 10, elapsed: 5) == 5)
        #expect(ClutterStore.forecast(files: 4000, previous: 8000, duration: 100, elapsed: 2) == nil)
        #expect(ClutterStore.forecast(files: 4000, previous: 0, duration: 0, elapsed: 2) == nil)
        var coverage = ScanCoverage()
        coverage.add(ScanIssues(), root: .absent)
        #expect(!coverage.partial)
        coverage.add(ScanIssues(), root: .tccDenied)
        #expect(coverage.partial && coverage.requiresDiskAccess && coverage.access == 1)
        var issue = ScanIssues()
        issue.permissionDenied = 3
        coverage.add(issue, root: .posixDenied)
        #expect(coverage.access == 4)
        #expect(AssistantStore.mayIncludePersonalData("See /Users/example/Documents"))
        for sample in ["github_pat_example", "ghp_example", "Bearer example", "test@example.invalid", "~/Desktop"] {
            #expect(AssistantStore.mayIncludePersonalData(sample))
        }
        #expect(!AssistantStore.mayIncludePersonalData("How do I free disk space?"))
    }
}
