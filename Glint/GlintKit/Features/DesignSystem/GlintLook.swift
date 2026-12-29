import SwiftUI

/// A theme changes surfaces and accents. Warning, danger and accessibility colours stay semantic.
enum GlintLook: String, CaseIterable, Sendable {
    case glass, blue, apricot

    static func selected(_ raw: String) -> Self { Self(rawValue: raw) ?? .glass }

    var name: String {
        switch self {
        case .glass: L("청록 유리", "Sea Glass")
        case .blue: L("블루", "Blue")
        case .apricot: L("살구", "Apricot")
        }
    }

    var radius: CGFloat {
        switch self {
        case .glass: 15
        case .blue: 11
        case .apricot: 19
        }
    }

    func mesh(dark: Bool) -> [UInt32] {
        switch self {
        case .glass: dark ? GlintRawPalettes.meshDark : GlintRawPalettes.meshLight
        case .blue: dark
            ? [0x133568, 0x101C32, 0x1C3963, 0x23264D, 0x163459, 0x0C1727, 0x254886, 0x10264C,
               0x172959, 0x0F1A2E, 0x183866, 0x183661, 0x111D37, 0x1E3454, 0x0E182B, 0x184454]
            : [0xBECFF9, 0xF3F6FE, 0xBEDDFE, 0xD4D6FF, 0xC7DBFF, 0xF4F7FD, 0xB8D5FF, 0xBED7FF,
               0xD5DBFF, 0xF2F6FB, 0xA8CCFD, 0xDAE8FF, 0xB9DAFF, 0xE3EBFA, 0xF3F6FD, 0xB9E8FB]
        case .apricot: dark
            ? [0x492230, 0x251C25, 0x562B25, 0x392039, 0x3E292C, 0x201A20, 0x5A3329, 0x4B283B,
               0x42312B, 0x211920, 0x4B2C29, 0x392944, 0x532E23, 0x342529, 0x261F29, 0x452541]
            : [0xFFCBB0, 0xFFF6EF, 0xFFDDC2, 0xFFCDD7, 0xFFDFC4, 0xFFF8F2, 0xFFCBAD, 0xFFD9DC,
               0xFFE7BD, 0xFFF7F2, 0xFFD8BC, 0xF8DDE7, 0xFFD5B4, 0xFFEEDE, 0xFFF8F3, 0xFFD7E3]
        }
    }

    func palette(dark: Bool, contrast: Bool) -> GlintPalette {
        guard !contrast else { return GlintTheme.fixed(dark: dark, increaseContrast: true) }
        var p = GlintTheme.adaptive
        guard self != .glass else { return p }
        let blue = self == .blue
        p.accentFill = .hex(blue ? 0x235DC6 : 0xB44215)
        p.accentText = .hex(blue ? (dark ? 0x96C5FF : 0x154DA8) : (dark ? 0xFFB691 : 0x963408))
        p.accentSoft = .hex(blue ? (dark ? 0x1B365C : 0xE2EDFF) : (dark ? 0x4D2923 : 0xFFE7D9))
        p.accentEdge = p.accentText.opacity(0.7)
        p.accentStroke = p.accentText.opacity(0.58)
        p.mesh = mesh(dark: dark).map { Color.hex($0) }
        p.backdrop = p.mesh[5]
        p.calmWash = p.backdrop
        return p
    }
}

extension EnvironmentValues {
    @Entry var glintLook: GlintLook = .glass
}

struct GlintLookPicker: View {
    @AppStorage(PrefKey.look.rawValue) private var raw = GlintLook.glass.rawValue
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Picker(L("디자인", "Theme"), selection: Binding(
            get: { GlintLook.selected(raw) }, set: { raw = $0.rawValue }
        )) {
            ForEach(GlintLook.allCases, id: \.self) { look in
                Label {
                    Text(look.name)
                } icon: {
                    Image(systemName: "circle.fill")
                        .foregroundStyle(look.palette(dark: scheme == .dark, contrast: false).accentFill)
                }
                .tag(look)
            }
        }
        .pickerStyle(.segmented)
        .help(L("메인 창과 Mac 상태에 바로 적용돼요.", "Applies immediately to the main window and Mac Status."))
    }
}
