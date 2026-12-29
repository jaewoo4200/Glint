import GlintCore
import SwiftUI

/// One picture of a similar group: the thumbnail (through the store, so the live app draws it with ImageIO and the
/// fake world draws its sample deterministically; a glyph until it arrives or when there is none), then the name (two
/// lines, cut in the middle only past that), size · pixels, and the folder (head-truncated). The keeper wears "보관"
/// where the others have their checkbox; a keeper picked from another tab shows its checked box too, so it can be
/// cleared here. The card is a row button (a click highlights it); the checkbox is its own button beside it.
struct ClutterSimilarCard: View {
    let file: ClutterFile
    let isKeeper: Bool
    let isHighlighted: Bool
    let onSelect: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: ImageThumbnail?

    var body: some View {
        let store = model.clutter
        let checked = store.isSelected(file)
        let dimensions = store.dimensions(of: file)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                picture
                Text(file.candidate.name)
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                Text(Self.facts(file, dimensions: dimensions))
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                Text(Self.folder(file))
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .padding(ClutterLayout.similarCardInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.tile, style: .continuous))
        }
        .buttonStyle(GlintRowButtonStyle(isSelected: isHighlighted, focusID: "similar.\(file.id)"))
        .help(ClutterCopy.displayPath(file.candidate))
        .accessibilityLabel(file.candidate.name)
        .accessibilityValue(Self.accessibilityValue(file, dimensions: dimensions, keeper: isKeeper, checked: checked))
        .accessibilityAddTraits(isHighlighted ? [.isSelected] : [])
        .overlay(alignment: .topLeading) { mark(store: store, checked: checked) }
        .task(id: file.id) { thumbnail = await store.thumbnail(for: file) }
    }

    private var picture: some View {
        ZStack {
            RoundedRectangle(cornerRadius: ClutterLayout.similarThumbRadius, style: .continuous).fill(p.sunken)
            if let thumbnail {
                Image(decorative: thumbnail.image, scale: max(displayScale, 1))
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
            } else {
                Image(systemName: "photo")
                    .font(GlintTheme.Typography.glyphEmpty)
                    .foregroundStyle(p.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: ClutterLayout.similarThumbHeight)
        .clipShape(RoundedRectangle(cornerRadius: ClutterLayout.similarThumbRadius, style: .continuous))
        .accessibilityHidden(true)
    }

    /// The checkbox (or the keeper's "보관"), on a raised chip so it reads over any picture.
    @ViewBuilder
    private func mark(store: ClutterStore, checked: Bool) -> some View {
        let locked = !checked && !store.canSelect(file)
        HStack(spacing: GlintTheme.Space.xs) {
            if !isKeeper || checked {
                TriStateCheckbox(state: checked ? .on : .off, label: L("\(file.candidate.name) 선택", "Select \(file.candidate.name)"), disabled: locked,
                                 size: GlintTheme.Size.itemCheckbox, help: locked ? store.lockReason(file) : nil) {
                    store.toggle(file)
                }
            }
            if isKeeper {
                GlintBadge(text: ClutterCopy.keeperBadge, symbol: "pin.fill")
            }
        }
        .padding(GlintTheme.Space.xs)
        .background(RoundedRectangle(cornerRadius: ClutterLayout.similarThumbRadius, style: .continuous).fill(p.raised))
        .padding(ClutterLayout.similarCardInset + GlintTheme.Space.xs)
    }

    /// "2.9 MB · 4032 × 3024".
    static func facts(_ file: ClutterFile, dimensions: ImageDimensions?) -> String {
        let size = ClutterCopy.bytes(file.candidate.allocatedBytes)
        return dimensions.map { "\(size) · \(ClutterCopy.dimensions($0))" } ?? size
    }

    /// The folder the picture is in ("~/Pictures/여행 2026").
    static func folder(_ file: ClutterFile) -> String {
        (ClutterCopy.displayPath(file.candidate) as NSString).deletingLastPathComponent
    }

    static func accessibilityValue(_ file: ClutterFile, dimensions: ImageDimensions?, keeper: Bool, checked: Bool) -> String {
        let state = keeper ? ClutterCopy.keeperBadge : (checked ? L("선택됨", "Selected") : L("선택 안 됨", "Not selected"))
        return "\(state), \(facts(file, dimensions: dimensions)), \(folder(file))"
    }
}
