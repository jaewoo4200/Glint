import Foundation
import GlintCore

// ClutterStore · 유사 이미지: the engine's similar-image groups as the tab lists them. The keeper is each group's first
// file ("보관"); the engine's order is only a suggestion, so a new keeper reorders the group here, as the duplicates
// tab's "이 사본만 남기기" does. Nothing is preselected, and none of this touches `foundBytes` (the sidebar badge, the
// 점검 tile and last-scans): similar images are listed, not found.
extension ClutterStore {
    /// The longer side of the cards' thumbnails, in pixels (two points per pixel on a Retina screen).
    static let thumbnailPixels = 320

    public var similarGroups: [SimilarImageGroup] { result?.similarGroups ?? [] }

    public func files(in group: SimilarImageGroup) -> [ClutterFile] {
        group.files.compactMap(file)
    }

    public func similarGroup(of file: ClutterFile) -> SimilarImageGroup? {
        file.similarGroup.flatMap { similarIndex[$0] }
    }

    /// The first file of its similar group: the picture "사본 선택" keeps and the card marks "보관".
    public func isSimilarKeeper(_ file: ClutterFile) -> Bool { similarGroup(of: file)?.files.first == file.id }

    /// Pixel size as shown, from the engine's decode.
    public func dimensions(of file: ClutterFile) -> ImageDimensions? {
        similarGroup(of: file)?.dimensionsByFile[file.id]
    }

    /// Pictures beyond each group's keeper (what "모든 사본 선택" selects).
    public var similarCopyCount: Int { similarGroups.reduce(0) { $0 + max($1.files.count - 1, 0) } }

    /// Every group member, keepers included.
    public var similarMemberCount: Int { similarGroups.reduce(0) { $0 + $1.files.count } }

    /// Image candidates the scan did not compare (over the engine's limit): the panel says so, it is not an error.
    public var similarImagesNotCompared: Int { result?.similarImagesNotCompared ?? 0 }

    /// Image candidates that could not be read or decoded: in no group, and the panel says how many.
    public var similarImagesUnreadable: Int { result?.similarImagesUnreadable ?? 0 }

    /// Groups with at least one member matching the search; a matching group always shows all its members.
    public var visibleSimilarGroups: [SimilarImageGroup] {
        guard isSearching else { return similarGroups }
        return similarGroups.filter { files(in: $0).contains(where: matchesSearch) }
    }

    // MARK: Selection

    /// Keeps the group's keeper and selects every other picture that can be picked.
    public func selectSimilarCopies(in group: SimilarImageGroup) {
        guard let keeper = group.files.first else { return }
        selected.remove(keeper)
        for key in group.files.dropFirst() {
            if let file = file(key), canSelect(file) { selected.insert(key) }
        }
    }

    /// The header's "모든 사본 선택" and its box: every group on screen; groups a search hides stay as they are.
    public func selectAllSimilarCopies() { for group in visibleSimilarGroups { selectSimilarCopies(in: group) } }

    /// The header box's other half: clears every member of the groups on screen.
    public func clearSimilarSelection() { for group in visibleSimilarGroups { selected.subtract(group.files) } }

    /// Every picture but the keeper is selected and the keeper is not.
    public func similarCopiesSelected(in group: SimilarImageGroup) -> Bool {
        guard let keeper = group.files.first else { return true }
        return !selected.contains(keeper) && group.files.dropFirst().allSatisfy { selected.contains($0) }
    }

    /// `similarCopiesSelected` for every group on screen.
    public var allSimilarCopiesSelected: Bool { visibleSimilarGroups.allSatisfy(similarCopiesSelected(in:)) }

    /// "이 사진만 남기기": makes this picture the group's keeper and selects the others for the confirm sheet.
    public func keepSimilar(_ file: ClutterFile) {
        guard phase == .results, let gid = file.similarGroup, var updated = result,
              let index = updated.similarGroups.firstIndex(where: { $0.id == gid }),
              updated.similarGroups[index].files.contains(file.id) else { return }
        updated.similarGroups[index].files.removeAll { $0 == file.id }
        updated.similarGroups[index].files.insert(file.id, at: 0)
        result = updated
        selectSimilarCopies(in: updated.similarGroups[index])
    }

    // MARK: Thumbnails

    /// The card's picture, drawn once per result through `Services.imageThumbnails` (nil: the card keeps its glyph).
    public func thumbnail(for file: ClutterFile) async -> ImageThumbnail? {
        if let cached = thumbnailCache.value(for: file.id) { return cached }
        guard let made = await services.imageThumbnails.thumbnail(for: file.candidate, maxPixelSize: Self.thumbnailPixels)
        else { return nil }
        // The result may have changed while it was drawn (a new scan): keep it only for a file still listed.
        if self.file(file.id) != nil { thumbnailCache.insert(made, for: file.id) }
        return made
    }
}
