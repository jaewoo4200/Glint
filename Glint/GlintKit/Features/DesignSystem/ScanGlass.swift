import SwiftUI

/// Local to the checkup view. Pointer updates are consumed by the lens, not the scanner.
@Observable final class ScanFocus {
    private(set) var pointer = CGPoint.zero
    private(set) var highlighted: Int?
    private(set) var overRing = false
    private(set) var showsPercent = false
    private(set) var pulseAt: Double?

    /// The first sector starts at twelve o'clock. Ignore the centre where the angle is unstable.
    static func sector(_ point: CGPoint, count: Int) -> Int? {
        let radius = hypot(point.x, point.y)
        guard count > 0, radius >= 0.52, radius <= 1.001 else { return nil }
        let turn = atan2(point.x, -point.y) / (2 * Double.pi)
        return min(count - 1, Int((turn < 0 ? turn + 1 : turn) * Double(count)))
    }

    func hover(_ location: CGPoint?, diameter: CGFloat, count: Int) {
        guard let location, diameter > 0 else { clear(); return }
        let point = CGPoint(x: location.x * 2 / diameter - 1, y: location.y * 2 / diameter - 1)
        guard hypot(point.x, point.y) <= 1.001 else { clear(); return }
        if !overRing { overRing = true }
        pointer = point
        let index = Self.sector(point, count: count)
        if index != highlighted { highlighted = index }
    }

    func hoverRow(_ index: Int, count: Int, inside: Bool) {
        guard inside else {
            if !overRing && highlighted == index { clear() }
            return
        }
        guard (0..<count).contains(index) else { return }
        overRing = false
        highlighted = index
        let angle = (Double(index) + 0.5) * 2 * Double.pi / Double(count)
        pointer = CGPoint(x: sin(angle) * 0.88, y: -cos(angle) * 0.88)
    }

    func clear() {
        overRing = false
        pointer = .zero
        highlighted = nil
    }

    func swap(at time: Double) {
        showsPercent.toggle()
        pulseAt = time
    }

    static func pulse(elapsed: Double) -> Double? {
        guard elapsed >= 0, elapsed < 0.85 else { return nil }
        return 1 - pow(1 - elapsed / 0.85, 2.4)
    }
}

/// Keep the actual system material outside the moving highlights. This lets the compositor
/// sample Glint's backdrop while the small reflection layer follows the pointer.
struct ScanGlass: ViewModifier {
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    func body(content: Content) -> some View {
        if a.reduceTransparency || a.increaseContrast {
            content
                .background(Circle().fill(p.chromeOpaque))
                .overlay(Circle().strokeBorder(p.controlStroke, lineWidth: 1))
        } else {
            content.background {
                Circle()
                    .fill(p.highlight.opacity(0.07))
                    .glassEffect(a.reduceMotion ? .clear : .clear.interactive(), in: Circle())
                    .shadow(color: Color.black.opacity(0.09), radius: 16, y: 9)
            }
        }
    }
}

struct ScanLensReflection: View {
    let stage: Int?
    let focus: ScanFocus
    @Environment(\.glintMotionTime) private var frozen
    @Environment(\.glintMotionTimeScale) private var scale
    @Environment(\.appearsActive) private var active
    @Environment(\.colorScheme) private var scheme
    @GlintA11yState private var a
    @State private var time = 0.0
    @State private var stagePulse: Double?
    @State private var drift = CGPoint.zero

    var body: some View {
        let running = active && stage != nil && frozen == nil && !a.reduceMotion
        let t = a.reduceMotion ? 0 : frozen ?? time / max(0.01, scale)
        let point = a.reduceMotion ? CGPoint.zero : frozen == nil ? drift : focus.pointer
        let now = frozen ?? ProcessInfo.processInfo.systemUptime
        let impact = max(stagePulse ?? -.infinity, focus.pulseAt ?? -.infinity)
        let pulse = a.reduceMotion || (!active && frozen == nil) ? nil : ScanFocus.pulse(elapsed: now - impact)
        let reflection = LensReflection(time: t, pointer: point, dark: scheme == .dark, pulse: pulse)
        Canvas { context, size in
            reflection.draw(in: &context, size: size)
        }
        .padding(-14)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: running) {
            guard running else { return }
            let base = time
            var last = 0.0
            await GlintScanClock.run(period: GlintTheme.Motion.cometTick) { elapsed in
                let weight = 1 - exp(-max(0, elapsed - last) * 15)
                let target = focus.pointer
                drift.x += (target.x - drift.x) * weight
                drift.y += (target.y - drift.y) * weight
                time = base + elapsed
                last = elapsed
            }
        }
        .onChange(of: stage) { previous, next in
            if let previous, let next, next > previous, running {
                stagePulse = ProcessInfo.processInfo.systemUptime
            }
        }
    }
}

/// The thin outer mark is independent of the coloured surface so it also works in high contrast.
struct ScanFocusArc: View {
    let focus: ScanFocus
    let count: Int
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let simple = a.reduceTransparency || a.increaseContrast
        ZStack {
            if let index = focus.highlighted, (0..<count).contains(index) {
                let span = 1 / Double(count)
                Circle().trim(from: Double(index) * span + 0.009, to: Double(index + 1) * span - 0.009)
                    .stroke(simple ? p.accentText : p.accentText.opacity(0.82), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(-6)
                    .id(index)
                    .transition(.opacity)
            }
        }
        .animation(a.reduceMotion ? nil : .easeOut(duration: 0.14), value: focus.highlighted)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A clear meniscus: opposed specular edges, a soft reflection and a transient pressure
/// wave. All three stay within the lens. No coloured paint behind the type.
private struct LensReflection {
    let time: Double
    let pointer: CGPoint
    let dark: Bool
    let pulse: Double?

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let r = min(size.width, size.height) / 2
        guard r > 0 else { return }
        context.translateBy(x: size.width / 2, y: size.height / 2)
        func disk(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
        }
        let t = time * 0.67
        let angle = -2.2 + 0.31 * sin(t) + pointer.x * 0.72 - pointer.y * 0.42
        let light = CGPoint(x: r * (0.65 * cos(angle) + pointer.x * 0.62),
                            y: r * (0.87 * sin(angle) + pointer.y * 0.58))
        let white = Color.white
        let ink = Color.black
        let edge = Gradient(stops: [
            .init(color: white.opacity(0.82), location: 0),
            .init(color: white.opacity(0.13), location: 0.14),
            .init(color: ink.opacity(0.09), location: 0.28),
            .init(color: white.opacity(0.82), location: 0.47),
            .init(color: white.opacity(0.04), location: 0.59),
            .init(color: ink.opacity(0.12), location: 0.75),
            .init(color: white.opacity(0.82), location: 1)
        ])
        context.clip(to: disk(r))
        context.fill(disk(r), with: .radialGradient(Gradient(colors: [white.opacity(dark ? 0.085 : 0.36), .clear]),
                                                     center: light, startRadius: 0, endRadius: r * 1.2))
        let rim = Gradient(stops: [
            .init(color: .clear, location: 0.79),
            .init(color: ink.opacity(dark ? 0.10 : 0.045), location: 0.92),
            .init(color: white.opacity(dark ? 0.09 : 0.22), location: 0.982),
            .init(color: .clear, location: 1)
        ])
        context.fill(disk(r), with: .radialGradient(rim, center: .zero, startRadius: 0, endRadius: r))
        context.stroke(disk(r - 1), with: .conicGradient(edge, center: .zero, angle: .radians(angle)), lineWidth: 1.25)
        // A broad moving reflection on the opposite bevel, fading before the text.
        let reflected = CGPoint(x: -light.x * 1.42, y: -light.y * 1.22)
        context.stroke(disk(r - 4.1),
                       with: .radialGradient(Gradient(colors: [white.opacity(dark ? 0.14 : 0.44), .clear]),
                                              center: reflected, startRadius: 0, endRadius: 0.78 * r),
                       lineWidth: 4.5)
        if let pulse {
            let radius = r * (0.60 + 0.39 * pulse)
            context.stroke(disk(radius), with: .color(white.opacity(0.46 * (1 - pulse))), lineWidth: 2.4 - pulse)
        }
    }
}
