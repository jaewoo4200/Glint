import SwiftUI

/// The light is decorative. Its position never changes the actual stage fraction.
struct ScanSweep: Equatable {
    let start: Double
    let end: Double
    let opacity: Double

    init(time: Double, index: Int, span: Double, gap: Double, fraction: Double) {
        let cycle = time / GlintTheme.Motion.sweepRevolution
        let unit = cycle - floor(cycle)
        let origin = Double(index) * span + gap / 2
        let length = max(0, span - gap) * min(1, max(0, fraction))
        let ease = unit * unit * (3 - 2 * unit)
        end = origin + length * ease
        start = max(origin, end - min(0.13, length * 0.58))
        opacity = min(1, min(unit, 1 - unit) * 7)
    }
}

/// Isolate the ticking state from the labels, rows, and progress interpolation.
struct ScanLight: View {
    let index: Int
    let span: Double
    let gap: Double
    let fraction: Double
    let width: CGFloat
    let diameter: CGFloat
    @Environment(\.glintPalette) private var p
    @Environment(\.glintMotionTime) private var frozen
    @Environment(\.glintMotionTimeScale) private var scale
    @Environment(\.appearsActive) private var active
    @Environment(\.colorScheme) private var scheme
    @GlintA11yState private var a
    @State private var phase = 0.0

    var body: some View {
        let ticking = active && frozen == nil && !a.reduceMotion
        let light = ScanSweep(time: frozen ?? phase / max(0.01, scale), index: index, span: span, gap: gap,
                              fraction: fraction)
        let angle = light.end * 2 * Double.pi
        let tint = scheme == .dark ? Color(red: 0.38, green: 1, blue: 0.93) : p.accentStroke
        let size = diameter > 100 ? width * 1.52 : width
        ZStack {
            Circle().trim(from: light.start, to: light.end)
                .stroke(AngularGradient(colors: [tint.opacity(0), tint.opacity(0.54), tint], center: .center,
                                        startAngle: .degrees(light.start * 360), endAngle: .degrees(light.end * 360)),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
            Circle().fill(tint)
                .frame(width: size, height: size)
                .overlay { Circle().fill(.white).padding(size * 0.24) }
                .shadow(color: tint.opacity(a.reduceTransparency ? 0 : 0.58), radius: width * 0.85)
                .offset(x: cos(angle) * diameter / 2, y: sin(angle) * diameter / 2)
        }
        .rotationEffect(.degrees(-90))
        .opacity(light.opacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: ticking) {
            guard ticking else { return }
            let base = phase
            await GlintScanClock.run(period: GlintTheme.Motion.cometTick) { phase = base + $0 }
        }
    }
}

struct ScanDial: View {
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        ZStack {
            if !a.reduceTransparency && !a.increaseContrast {
                Circle().fill(RadialGradient(colors: [p.panel.opacity(0.08), p.panel.opacity(0.36)],
                                             center: .center, startRadius: 30, endRadius: 115))
                    .overlay { Circle().strokeBorder(p.highlight.opacity(0.64), lineWidth: 1) }
            }
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                for i in 0..<60 {
                    let major = i.isMultiple(of: 5)
                    let rect = CGRect(x: -0.75, y: 5 - size.height / 2, width: 1.5, height: major ? 6 : 2.5)
                    context.fill(Path(roundedRect: rect, cornerRadius: 0.75),
                                 with: .color(p.accentFill.opacity(major ? 0.42 : 0.17)))
                    context.rotate(by: .degrees(6))
                }
            }
        }
        .padding(10)
        .accessibilityHidden(true)
    }
}

struct ScanActivityMark: View {
    @Environment(\.glintPalette) private var p
    @Environment(\.appearsActive) private var active
    @Environment(\.glintMotionTime) private var frozen
    @GlintA11yState private var a
    var body: some View {
        Image(systemName: "waveform")
            .symbolEffect(.variableColor.iterative, options: .repeating.speed(1.4),
                          isActive: active && !a.reduceMotion && frozen == nil)
            .foregroundStyle(p.accentText)
            .accessibilityHidden(true)
    }
}

struct ScanLensButtonStyle: ButtonStyle {
    @GlintA11yState private var a

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !a.reduceMotion ? 0.978 : 1)
            .brightness(configuration.isPressed ? 0.025 : 0)
            .animation(a.reduceMotion ? nil : .spring(duration: 0.36, bounce: 0.14), value: configuration.isPressed)
    }
}
