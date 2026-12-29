import SwiftUI

/// A static blue-green wash. No animation or extra sampling in a menu bar window.
struct StatusBackdrop: View {
    @Environment(\.glintLook) private var look
    @Environment(\.colorScheme) private var scheme
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let dark = scheme == .dark
        if a.reduceTransparency || a.increaseContrast {
            p.chromeOpaque
        } else if look != .glass {
            let colors = look.mesh(dark: dark).map { Color.hex($0) }
            LinearGradient(colors: [colors[5], colors[1], colors[14]], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    RadialGradient(colors: [colors[6], .clear], center: .topTrailing, startRadius: 0,
                                   endRadius: look == .blue ? 225 : 345)
                    RadialGradient(colors: [colors[11], .clear], center: .bottomLeading, startRadius: 0, endRadius: 300)
                }
        } else {
            ZStack {
                LinearGradient(colors: dark
                    ? [Color(red: 0.045, green: 0.18, blue: 0.24), Color(red: 0.046, green: 0.085, blue: 0.16),
                       Color(red: 0.052, green: 0.073, blue: 0.125)]
                    : [Color(red: 0.86, green: 0.97, blue: 0.98), Color(red: 0.92, green: 0.95, blue: 1),
                       Color(red: 0.94, green: 0.96, blue: 0.99)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [.mint.opacity(dark ? 0.25 : 0.23), .clear],
                               center: UnitPoint(x: 0.92, y: 0.03), startRadius: 0, endRadius: 218)
                RadialGradient(colors: [.indigo.opacity(dark ? 0.22 : 0.10), .clear],
                               center: UnitPoint(x: 1, y: 0.67), startRadius: 0, endRadius: 300)
            }
        }
    }
}

/// Consistent edges across readings, recommendations and controls. Keep the system
/// material on the outer window so individual cards don't blur each other.
private struct StatusSurface: ViewModifier {
    @Environment(\.glintLook) private var look
    let tint: Color?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let opaque = a.reduceTransparency || a.increaseContrast
        let shape = RoundedRectangle(cornerRadius: look.radius, style: .continuous)
        content
            .background {
                if opaque {
                    shape.fill(p.sunken)
                } else {
                    shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.102 : 0.86),
                                                        .white.opacity(dark ? 0.056 : 0.56)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    if let tint { shape.fill(tint.opacity(dark ? 0.11 : 0.075)) }
                }
            }
            .overlay {
                shape.strokeBorder(opaque ? p.hairlineStrong : (tint?.opacity(0.36) ?? (dark ? .white.opacity(0.14) : .white.opacity(0.94))),
                                   lineWidth: opaque ? 1.2 : 0.8)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func statusSurface(tint: Color? = nil) -> some View { modifier(StatusSurface(tint: tint)) }
}

struct StatusCardButtonStyle: ButtonStyle {
    @Environment(\.glintLook) private var look
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: look.radius, style: .continuous)
        configuration.label
            .statusSurface(tint: hovered ? p.accentText : nil)
            .overlay { if configuration.isPressed { shape.fill(p.pressFill) } }
            .contentShape(shape)
            .onHover { hovered = $0 }
            .animation(a.reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
    }
}

struct StatusCardTitle: View {
    let symbol: String
    let title: String
    var link = false
    @Environment(\.glintPalette) private var p
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 17)
                .foregroundStyle(p.accentText)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(p.textPrimary)
                .lineLimit(1)
            if link {
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(p.textSecondary)
            }
        }
    }
}

/// Reuse the folder glyph at the same size as the menu item.
struct StatusMac: View {
    @Environment(\.glintPalette) private var p
    let desktop: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                let bezel = RoundedRectangle(cornerRadius: 6, style: .continuous)
                bezel.fill(.black.opacity(0.85))
                    .overlay { bezel.strokeBorder(.white.opacity(0.65), lineWidth: 0.8) }
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(LinearGradient(colors: [p.accentFill,
                                                   Color(red: 0.055, green: 0.18, blue: 0.41)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        RadialGradient(colors: [p.accentText.opacity(0.87), .clear], center: .topLeading, startRadius: 1, endRadius: 40)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .padding(2.6)
                Image("MenuBarIcon")
                    .renderingMode(.template)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.20), radius: 2, y: 1)
            }
            .frame(width: 56, height: 36)
            if desktop {
                Rectangle().fill(.gray.gradient).frame(width: 12, height: 5)
            }
            Capsule()
                .fill(LinearGradient(colors: [.gray, .white, .gray], startPoint: .leading, endPoint: .trailing))
                .frame(width: desktop ? 24 : 66, height: 3)
        }
        .shadow(color: .black.opacity(0.14), radius: 5, y: 3)
        .accessibilityHidden(true)
    }
}
