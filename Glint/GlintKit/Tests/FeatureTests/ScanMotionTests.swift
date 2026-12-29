import Foundation
import GlintCore
import Testing
@testable import GlintFeatures

@Suite struct ScanMotionTests {
    @Test func hoveringAStageAndItsArcPicksTheSameRow() {
        let lens = ScanFocus()
        for i in 0..<6 {
            lens.hoverRow(i, count: 6, inside: true)
            let xy = lens.pointer
            #expect(ScanFocus.sector(xy, count: 6) == i)
            lens.hoverRow(i, count: 6, inside: false)
            #expect(lens.highlighted == nil && lens.pointer == .zero)
            lens.hover(CGPoint(x: (1 + xy.x) * 116, y: (1 + xy.y) * 116), diameter: 232, count: 6)
            #expect(lens.highlighted == i && lens.overRing)
            lens.hoverRow(i, count: 6, inside: false)
            #expect(lens.highlighted == i)
        }
        lens.hover(nil, diameter: 232, count: 6)
        #expect(lens.highlighted == nil && !lens.overRing)
    }

    @Test func onlyTheAnnulusSelectsASector() {
        #expect(ScanFocus.sector(.zero, count: 6) == nil)
        #expect(ScanFocus.sector(CGPoint(x: 1, y: 1), count: 6) == nil)
        #expect(ScanFocus.sector(CGPoint(x: 0, y: -1), count: 6) == 0)
        #expect(ScanFocus.sector(CGPoint(x: -0.001, y: -0.98), count: 6) == 5)
        #expect(ScanFocus.sector(CGPoint(x: 0, y: -1), count: 0) == nil)
    }

    @Test func switchingMetricsKeepsFocusAndPulseSettles() {
        let focus = ScanFocus()
        focus.hoverRow(2, count: 6, inside: true)
        focus.swap(at: 1)
        #expect(focus.showsPercent && focus.pulseAt == 1 && focus.highlighted == 2)
        #expect(ScanFocus.pulse(elapsed: 0) == 0)
        #expect(ScanFocus.pulse(elapsed: -0.1) == nil)
        #expect(ScanFocus.pulse(elapsed: 0.85) == nil)
        focus.swap(at: 1.4)
        #expect(!focus.showsPercent && focus.pulseAt == 1.4)
    }

    @Test func separateSamplingAndFullCounts() {
        var p = ClutterProgress(phase: .hashing, filesSeen: 900, largeFound: 0, oldFound: 0, duplicateCandidates: 120)
        let passes: [ClutterProgress.DuplicatePass] = [.samples(1, of: 120), .samples(120, of: 120),
                                                      .full(1, of: 8), .full(8, of: 8)]
        var previous = CheckupStore.clutterProgress(p)
        for pass in passes {
            p.duplicatePass = pass
            let next = CheckupStore.clutterProgress(p)
            #expect(next > previous)
            previous = next
        }
        #expect(ClutterScanStage.hash(p) == .active("대조 8 / 8"))
    }

    @Test func glowRespectsGapsAndMeasuredProgress() {
        let span = 1.0 / 6
        for i in 0..<6 {
            for fraction in [0.05, 0.5, 1.0] {
                let start = Double(i) * span + 0.01
                for step in 0...120 {
                    let sweep = ScanSweep(time: Double(step) / 30, index: i, span: span, gap: 0.02, fraction: fraction)
                    #expect(sweep.start >= start && sweep.end >= sweep.start)
                    #expect(sweep.end <= start + (span - 0.02) * fraction)
                    #expect((0...1).contains(sweep.opacity))
                    if step == 0 { #expect(sweep.opacity == 0) }
                }
            }
        }
    }
}
