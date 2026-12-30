import Foundation
import GlintCore
import Observation
import UniformTypeIdentifiers

/// 잡동사니: large files, old files, duplicate groups, similar-image groups and the top-level items of ~/Downloads
/// found by one scan; everything review-only (nothing is preselected) and removed through the Trash. The similar-image
/// tab lives in ClutterStore+Similar.swift, the done screen's numbers and taking rows out in ClutterStore+Results.swift.
@Observable
public final class ClutterStore {
    public enum Phase: Equatable { case idle, scanning, results, removing, done }
    public enum Tab: String, CaseIterable, Identifiable {
        case large, old, duplicates, similar, downloads
        public var id: String { rawValue }
    }

    /// Order of the downloads list: largest first (the default) or the longest-held first (`addedAt`).
    public enum DownloadOrder: String, CaseIterable, Identifiable, Sendable {
        case largest, oldest
        public var id: String { rawValue }
    }

    public enum FileType: String, CaseIterable, Identifiable {
        case all, video, audio, image, archive, diskImage, installer, document, folder, other
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .all: L("모든 종류", "All types"); case .video: L("동영상", "Videos"); case .audio: L("음악", "Music"); case .image: L("이미지", "Images")
            case .archive: L("압축 파일", "Archive"); case .diskImage: L("디스크 이미지", "Disk image"); case .installer: L("설치 파일", "Installers")
            case .document: L("문서", "Documents"); case .folder: L("폴더·패키지", "Folders and packages"); case .other: L("기타", "Other")
            }
        }
    }
    public var fileType: FileType = .all
    public static func type(of file: ClutterFile) -> FileType {
        if isFolder(file) { return .folder }
        let ext = URL(filePath: file.candidate.name).pathExtension.lowercased()
        if ["dmg", "iso", "img", "sparseimage"].contains(ext) { return .diskImage }
        if ["pkg", "mpkg"].contains(ext) { return .installer }
        if ["zip", "7z", "rar", "gz", "bz2", "xz", "tar", "zst"].contains(ext) { return .archive }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .text) || type.conforms(to: .pdf) || type.conforms(to: .spreadsheet)
            || type.conforms(to: .presentation) || ["doc", "docx", "pages"].contains(ext) { return .document }
        return .other
    }

    /// Age chips of the downloads tab: items that arrived at least this long before the scan (`addedAt`).
    public enum DownloadAge: Int, CaseIterable, Identifiable, Sendable {
        case week = 7, month = 30, halfYear = 182, year = 365
        public var id: Int { rawValue }
        public var days: Int { rawValue }
    }

    /// One line of the done screen: what went to the Trash, per kind (each file counted once).
    public struct DoneLine: Identifiable, Equatable, Sendable {
        public var kind: ClutterKind
        public var count: Int
        public var bytes: ByteCount
        public var id: String { kind.rawValue }
    }

    public private(set) var phase: Phase = .idle
    public private(set) var progress: ClutterProgress?
    /// Every assignment (a scan, 처음으로, ignoring or moving files) rebuilds the lookup indexes below.
    /// Set only by this store (a scan, 처음으로, ignoring or moving files, a new keeper); `internal(set)` so its
    /// extensions in the module's other files can.
    public internal(set) var result: ClutterResult? {
        didSet { rebuildIndexes() }
    }
    public internal(set) var selected: Set<LocationKey> = []
    public private(set) var report: DisposalReport?
    public private(set) var itemResults: [DisposalItemResult] = []
    public private(set) var removingProgress: DisposalProgress?
    /// The running removal's items in plan order (the removing screen's live list).
    private(set) var removingOrder: [LocationKey] = []
    /// The running (or last) removal's plan: the removing screen's reveal plays once per run.
    private(set) var removingRunID: UUID?
    /// This store's last finished scan (the idle screen's "지난 잡동사니 스캔"; persisted through `services.lastScans`).
    private(set) var lastScan: ModuleScanSummary?
    /// A dry run for the confirm sheet is in flight: a second press is ignored.
    private(set) var isPlanning = false
    /// The dry run has taken long enough to say so: the bar's primary shows its spinner (`isBusy`: the title stays, and
    /// VoiceOver hears "준비 중"), and on the done screen the row being retried says "준비 중". Set only after
    /// `planningNoticeDelay`, so a quick dry run never flickers the bar.
    private(set) var showsPlanning = false
    /// The done-screen row whose "다시 시도" dry run is in flight (nil for the review's dry run).
    private(set) var retryingID: LocationKey?
    /// Seconds the removals behind the done screen took, summed over its runs: a retry adds its own run's time, never
    /// the time the user spent reading the done screen or the sheet before it (the merged report's dates span that).
    /// Nil until a run has reported its finish.
    private(set) var removalSeconds: TimeInterval?
    static let planningNoticeDelay: Duration = .milliseconds(250)
    public var tab: Tab = .large
    /// Downloads tab: list order and the age chip in force (nil: every item).
    public var downloadOrder: DownloadOrder = .largest
    public var downloadAge: DownloadAge?
    /// Downloads tab: only the browsers' unfinished downloads (the "미완료" chip). Combines with the age chip.
    public var incompleteOnly = false
    public var focusCommonFolders = false
    public var skipBuildFolders = false
    private(set) var previousFiles = 0
    private(set) var previousSeconds = 0.0
    private(set) var walkRate = 0
    private(set) var suggestBuildExclusion = false
    var liveRate: String? {
        guard !paused, progress?.phase == .walking, walkRate > 0 else { return nil }
        return L("\(walkRate.formatted())개/초", "\(walkRate.formatted()) files/s")
    }

    static func forecast(files: Int, previous: Int, duration: Double, elapsed: Double) -> Int? {
        guard previous >= 2000, duration.isFinite, (2...86400).contains(duration),
              elapsed.isFinite, elapsed >= 1, elapsed < duration,
              files >= previous / 10, files < previous else { return nil }
        let observed = elapsed * Double(previous) / Double(max(files, 1))
        guard (0.4...1.6).contains(observed / duration) else { return nil }
        return max(1, Int((0.65 * observed + 0.35 * duration - elapsed).rounded()))
    }
    var estimatedWalkSeconds: Int? {
        guard !paused, let progress, progress.phase == .walking else { return nil }
        return Self.forecast(files: progress.filesSeen, previous: previousFiles, duration: previousSeconds, elapsed: session.activeSeconds)
    }
    public private(set) var paused = false
    public private(set) var session = ClutterSession()
    public func togglePause() {
        guard phase == .scanning else { return }
        paused.toggle()
        session.setPaused(paused)
    }
    public private(set) var lastScanFocused = false
    public var largeThresholdMB: Int
    public var oldMonths: Int
    /// Review search (toolbar `.searchable`): matches the file name or its path.
    public var searchText = ""
    /// The toolbar search field has keyboard focus (the review reports it): the bar's ⌘⌫ steps aside then, so the field
    /// deletes to the start of the line instead of the bar opening the confirm sheet.
    var isEditingSearch = false

    /// Decimal megabyte, the unit every label uses (ByteCountText, "100 MB 이상"; DESIGN.md §12.2).
    static let megabyte: ByteCount = 1_000_000
    /// Old files below this size and duplicates below this size are not looked at (the idle panel says so).
    static let oldMinimumMB = 10
    static let duplicateMinimumMB = 1

    private let defaults: UserDefaults
    /// Identity of the dry run the store is waiting for. A new request, a new scan, 처음으로 and leaving the screen
    /// each change it, so a dry run (or its delayed busy notice) that comes back for an older state is dropped.
    @ObservationIgnored private var planningToken = 0
    private var task: Task<Void, Never>?
    /// Bytes, kind, name and path of every planned item, kept when `remove(_:)` starts (the rows are gone once it
    /// finishes).
    private(set) var removedSnapshot: [LocationKey: (bytes: ByteCount, kind: ClutterKind, name: String, path: String)] = [:]
    /// The result's files by key and its duplicate groups by id, rebuilt whenever `result` changes. The review asks for
    /// group members, totals and the keeper rule several times per render (every checkbox click redraws it), so these
    /// are dictionary lookups, never scans of every file. Derived from `result`, which is what views observe.
    @ObservationIgnored private var fileIndexStorage: [LocationKey: ClutterFile] = [:]
    @ObservationIgnored private var groupIndexStorage: [Int: DuplicateGroup] = [:]
    @ObservationIgnored private var similarIndexStorage: [Int: SimilarImageGroup] = [:]
    /// Paths of the unfinished downloads that may still be arriving: they, and anything inside them, cannot be picked.
    @ObservationIgnored private var arrivingPathsStorage: Set<String> = []
    /// Thumbnails already drawn for this result (the similar tab's cards ask again whenever they scroll back).
    /// Bounded (`thumbnailCacheLimit`, least recently used out first): a library of grouped pictures never keeps
    /// hundreds of MB of bitmaps alive.
    @ObservationIgnored var thumbnailCache = ClutterThumbnailCache<ImageThumbnail>(capacity: ClutterStore.thumbnailCacheLimit)
    static let thumbnailCacheLimit = 300
    /// Why the last scan could not use the ignore list (it then listed everything, ignored files too); nil otherwise.
    public private(set) var lastError: GlintError?
    /// The indexes as read: each read registers `result` with observation, so a view that only asks them still redraws
    /// when the result changes.
    private var fileIndex: [LocationKey: ClutterFile] { access(keyPath: \.result); return fileIndexStorage }
    private var groupIndex: [Int: DuplicateGroup] { access(keyPath: \.result); return groupIndexStorage }
    var similarIndex: [Int: SimilarImageGroup] { access(keyPath: \.result); return similarIndexStorage }
    private var arrivingPaths: Set<String> { access(keyPath: \.result); return arrivingPathsStorage }

    let services: Services
    public init(services: Services, defaults: UserDefaults = .standard) {
        self.services = services
        self.defaults = defaults
        largeThresholdMB = max(defaults.integer(forKey: PrefKey.largeFileThresholdMB.rawValue), 0) == 0 ? 100 : defaults.integer(forKey: PrefKey.largeFileThresholdMB.rawValue)
        oldMonths = max(defaults.integer(forKey: PrefKey.oldFileMonths.rawValue), 0) == 0 ? 12 : defaults.integer(forKey: PrefKey.oldFileMonths.rawValue)
    }

    // MARK: Derived

    public var largeFiles: [ClutterFile] { result?.files.filter { $0.kinds.contains(.large) } ?? [] }
    public var oldFiles: [ClutterFile] { result?.files.filter { $0.kinds.contains(.old) } ?? [] }
    /// Top-level items of ~/Downloads in `downloadOrder` (size ties and the oldest order break on the name).
    public var downloadFiles: [ClutterFile] {
        let files = result?.files.filter { $0.kinds.contains(.download) } ?? []
        switch downloadOrder {
        case .largest:
            return files.sorted {
                $0.candidate.allocatedBytes != $1.candidate.allocatedBytes
                    ? $0.candidate.allocatedBytes > $1.candidate.allocatedBytes : $0.id < $1.id
            }
        case .oldest:
            return files.sorted {
                Self.addedDate($0) != Self.addedDate($1) ? Self.addedDate($0) < Self.addedDate($1) : $0.id < $1.id
            }
        }
    }

    /// When an item arrived: its birth time, else (a row from the home walk only) its modification date.
    static func addedDate(_ file: ClutterFile) -> Date { file.addedAt ?? file.modifiedAt }

    /// The date ages are told against: when the scan finished (the list is a picture of that moment).
    var ageReference: Date { result?.finishedAt ?? Date() }

    /// Whole days between the item's arrival and the scan ("N일 전 받음"); never negative.
    public func daysSinceAdded(_ file: ClutterFile) -> Int {
        max(Int(ageReference.timeIntervalSince(Self.addedDate(file)) / 86_400), 0)
    }

    /// Downloads that arrived at least `age` before the scan (the chip's count and filter), within the "미완료" chip
    /// when it is on.
    public func downloads(olderThan age: DownloadAge?) -> [ClutterFile] {
        let files = incompleteOnly ? downloadFiles.filter { $0.kinds.contains(.incompleteDownload) } : downloadFiles
        guard let age else { return files }
        return files.filter { daysSinceAdded($0) >= age.days }
    }

    /// The browsers' unfinished downloads in ~/Downloads (the "미완료" chip's count).
    public var incompleteDownloadCount: Int { result?.incompleteDownloads.count ?? 0 }

    /// An unfinished download that may still be arriving, or an item inside one: never selectable.
    public func isArriving(_ file: ClutterFile) -> Bool {
        if file.download?.isLikelyActive == true { return true }
        let paths = arrivingPaths
        return !paths.isEmpty && Self.ancestors(of: file.candidate.path).contains(where: paths.contains)
    }

    /// A folder or package: listed as one item, its size the sum of what is inside.
    static func isFolder(_ file: ClutterFile) -> Bool {
        file.candidate.fingerprint.fileType & 0o170000 == 0o040000
    }
    public var duplicateGroups: [DuplicateGroup] { result?.duplicateGroups ?? [] }
    public func files(in group: DuplicateGroup) -> [ClutterFile] {
        let index = fileIndex
        return group.files.compactMap { index[$0] }
    }
    /// The result's file for a key (nil once it left the result).
    func file(_ id: LocationKey) -> ClutterFile? { fileIndex[id] }
    /// The selection as it will be planned: an item inside a selected folder (a Downloads folder picked in its tab and
    /// a large file inside it picked in another) is left out, so it is counted and moved once, as part of the folder.
    public var effectiveSelection: Set<LocationKey> {
        let index = fileIndex
        return Self.outermost(selected, path: { index[$0]?.candidate.path })
    }

    public var selectedBytes: ByteCount {
        let index = fileIndex
        return Self.bytes(effectiveSelection.compactMap { index[$0] })
    }
    public var selectedCount: Int { effectiveSelection.count }

    /// The keys whose path has no ancestor among the other keys' paths (keys without a path are kept).
    static func outermost(_ keys: Set<LocationKey>, path: (LocationKey) -> String?) -> Set<LocationKey> {
        let paths = Set(keys.compactMap(path))
        return keys.filter { key in
            guard let p = path(key) else { return true }
            return !Self.ancestors(of: p).contains(where: paths.contains)
        }
    }

    /// "/a/b/c" → ["/a/b", "/a"].
    static func ancestors(of path: String) -> [String] {
        var out: [String] = []
        var current = Substring(path)
        while let slash = current.lastIndex(of: "/"), slash > current.startIndex {
            current = current[..<slash]
            out.append(String(current))
        }
        return out
    }

    /// Everything the review lists, each byte once: what the scan found (`foundBytes`) plus the Downloads items and
    /// similar images that are only listed, less the found files inside those (a Downloads folder already holds them).
    /// The review header's "목록 … 중 선택" uses it, so a selection can never exceed it; the sidebar badge and 점검 keep
    /// `foundBytes`.
    public var listedBytes: ByteCount {
        guard let result else { return 0 }
        let found: Set<ClutterKind> = [.large, .old, .duplicate]
        let listedDownloads = result.files.filter { $0.kinds.contains(.download) && $0.kinds.isDisjoint(with: found) }
        let folders = Set(listedDownloads.map(\.candidate.path))
        // A similar image inside a listed Downloads folder is already in that folder's size.
        let listedPictures = result.files.filter { file in
            file.kinds.contains(.similarImage) && file.kinds.isDisjoint(with: found.union([.download]))
                && !Self.ancestors(of: file.candidate.path).contains(where: folders.contains)
        }
        let listedOnly = listedDownloads + listedPictures
        let nested = result.files.filter { file in
            !file.kinds.isDisjoint(with: [.large, .old, .duplicate])
                && Self.ancestors(of: file.candidate.path).contains(where: folders.contains)
        }
        let nestedCopies = Set(result.duplicateGroups.flatMap { $0.files.dropFirst() })
        let nestedBytes = nested.reduce(ByteCount(0)) { total, file in
            // A nested duplicate copy counts in foundBytes once, at its group's size; a keeper only when large or old.
            if nestedCopies.contains(file.id), let gid = file.duplicateGroup,
               let group = result.duplicateGroups.first(where: { $0.id == gid }) {
                return total + (file.kinds.isDisjoint(with: [.large, .old]) ? group.allocatedBytes(for: file.id) : file.candidate.allocatedBytes)
            }
            return total + (file.kinds.isDisjoint(with: [.large, .old]) ? 0 : file.candidate.allocatedBytes)
        }
        return result.foundBytes + Self.bytes(listedOnly) - nestedBytes
    }

    /// Hero numeral of each tab: large bytes, old bytes, duplicate reclaimable bytes (the copies beyond the keeper).
    public func bytes(for tab: Tab) -> ByteCount {
        guard let result else { return 0 }
        switch tab {
        case .large: return result.largeBytes
        case .old: return result.oldBytes
        case .duplicates: return result.duplicateReclaimableBytes
        case .similar: return similarGroups.reduce(0) { $0 + $1.reclaimableBytes }
        case .downloads: return result.downloadBytes
        }
    }

    /// Files in the large / old tab, groups in the duplicates and similar tabs, items in the downloads tab.
    public func count(for tab: Tab) -> Int {
        switch tab {
        case .large: largeFiles.count
        case .old: oldFiles.count
        case .duplicates: duplicateGroups.count
        case .similar: similarGroups.count
        case .downloads: result?.files.filter { $0.kinds.contains(.download) }.count ?? 0
        }
    }

    /// Copies beyond each group's keeper (what "모든 복사본 선택" selects).
    public var duplicateCopyCount: Int { duplicateGroups.reduce(0) { $0 + max($1.files.count - 1, 0) } }

    /// Members of every duplicate group, keeper included (the duplicates list's rows under the group headers).
    public var duplicateMemberCount: Int { duplicateGroups.reduce(0) { $0 + $1.files.count } }

    /// The files a tab is made of (duplicates and similar: every group member).
    public func files(for tab: Tab) -> [ClutterFile] {
        switch tab {
        case .large: largeFiles
        case .old: oldFiles
        case .duplicates: duplicateGroups.flatMap { files(in: $0) }
        case .similar: similarGroups.flatMap { files(in: $0) }
        case .downloads: downloadFiles
        }
    }

    /// Selected files of a tab. Duplicates count the groups' own keys, so no member is resolved to its file.
    public func selectedCount(in tab: Tab) -> Int {
        switch tab {
        case .large, .old, .downloads: files(for: tab).filter { selected.contains($0.id) }.count
        case .duplicates: duplicateGroups.reduce(0) { $0 + $1.files.filter(selected.contains).count }
        case .similar: similarGroups.reduce(0) { $0 + $1.files.filter(selected.contains).count }
        }
    }

    public func selectedBytes(in tab: Tab) -> ByteCount {
        switch tab {
        case .large, .old, .downloads:
            return Self.bytes(files(for: tab).filter { selected.contains($0.id) })
        case .duplicates:
            let index = fileIndex
            return Self.bytes(duplicateGroups.flatMap { $0.files.filter(selected.contains) }.compactMap { index[$0] })
        case .similar:
            let index = fileIndex
            return Self.bytes(similarGroups.flatMap { $0.files.filter(selected.contains) }.compactMap { index[$0] })
        }
    }

    static func bytes(_ files: [ClutterFile]) -> ByteCount { files.reduce(0) { $0 + $1.candidate.allocatedBytes } }

    /// Items the scan saw but may only show (iCloud-synced Desktop & Documents): left out of every list.
    public var refusedCloudCount: Int { result?.refused.filter { $0.refusal == .cloudSynced }.count ?? 0 }

    // MARK: Search

    public var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    public func matchesSearch(_ file: ClutterFile) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return file.candidate.name.localizedStandardContains(query) || file.candidate.path.localizedStandardContains(query)
    }

    /// Large, old or downloads tab rows after the search filter (downloads: and the age chip; the duplicates tab uses
    /// `visibleDuplicateGroups`).
    public func visibleFiles(_ tab: Tab) -> [ClutterFile] {
        func matches(_ file: ClutterFile) -> Bool {
            matchesSearch(file) && (fileType == .all || Self.type(of: file) == fileType)
        }
        return switch tab {
        case .large: largeFiles.filter(matches)
        case .old: oldFiles.filter(matches)
        case .duplicates: visibleDuplicateGroups.flatMap { files(in: $0) }
        case .similar: visibleSimilarGroups.flatMap { files(in: $0) }
        case .downloads: downloads(olderThan: downloadAge).filter(matches)
        }
    }

    /// Groups with at least one member matching the search; a matching group always shows all its members.
    public var visibleDuplicateGroups: [DuplicateGroup] {
        guard isSearching else { return duplicateGroups }
        return duplicateGroups.filter { files(in: $0).contains(where: matchesSearch) }
    }

    // MARK: Scan

    public func startScan() {
        session.setPaused(false)
        paused = false
        let control = ClutterSession()
        session = control
        lastScanFocused = focusCommonFolders
        let profile = "clutter.v5.\(lastScanFocused).\(skipBuildFolders)"
        previousFiles = defaults.integer(forKey: profile + ".files")
        previousSeconds = defaults.double(forKey: profile + ".walk")
        walkRate = 0
        suggestBuildExclusion = false
        task?.cancel()
        phase = .scanning
        progress = nil
        result = nil
        selected = []
        report = nil
        itemResults = []
        searchText = ""
        downloadAge = nil
        incompleteOnly = false
        fileType = .all
        removalSeconds = nil
        thumbnailCache.removeAll()
        lastError = nil
        abandonPlanning()
        defaults.set(largeThresholdMB, forKey: PrefKey.largeFileThresholdMB.rawValue)
        defaults.set(oldMonths, forKey: PrefKey.oldFileMonths.rawValue)
        task = Task { [weak self] in
            guard let self else { return }
            let ignore = await loadIgnoreList()
            var request = ClutterRequest(roots: [.clutter(.home), .clutter(.downloads)],
                                         largeThreshold: ByteCount(largeThresholdMB) * Self.megabyte,
                                         oldThreshold: .seconds(Int64(oldMonths) * 30 * 86_400),
                                         oldMinimumBytes: ByteCount(Self.oldMinimumMB) * Self.megabyte,
                                         duplicateMinimumBytes: ByteCount(Self.duplicateMinimumMB) * Self.megabyte,
                                         ignore: ignore)
            guard !Task.isCancelled else { return }
            request.focusCommonFolders = lastScanFocused
            request.skipBuildFolders = skipBuildFolders
            request.session = control
            var walked = 0
            var walkSeconds = 0.0
            for await event in services.clutter.scan(request) {
                if Task.isCancelled { break }
                switch event {
                case .progress(let p):
                    if p.phase == .walking {
                        walked = p.filesSeen
                        walkSeconds = control.activeSeconds
                        if walkSeconds >= 0.5 { walkRate = Int(Double(walked) / walkSeconds) }
                    }
                    progress = p
                case .finished(let r):
                    guard !r.cancelled, session === control else { break }
                    if walked > 0 {
                        defaults.set(walked, forKey: profile + ".files")
                        defaults.set(walkSeconds, forKey: profile + ".walk")
                    }
                    suggestBuildExclusion = !request.skipBuildFolders && control.buildFolders >= 3
                    result = r
                    phase = .results
                    progress = nil
                    let summary = ModuleScanSummary(module: .clutter, finishedAt: r.finishedAt,
                                                    totalBytes: r.foundBytes, itemCount: r.foundCount)
                    lastScan = summary
                    try? await services.lastScans.save(((try? await services.lastScans.load()) ?? []).filter { $0.module != .clutter }
                        + [summary])
                }
            }
            guard session === control else { return }
            paused = false
            if phase == .scanning { phase = result == nil ? .idle : .results }
        }
    }

    /// The ignore list for a scan. One that cannot be read is reported (`lastError`, shown in the review header) and
    /// the scan goes on without it; removal still fails closed in the disposal engine.
    private func loadIgnoreList() async -> IgnoreMatcher {
        do { return try await services.ignoreList.load() } catch {
            Log.store.error("clutter: ignore list unavailable, scanning without it: \(String(describing: error), privacy: .private)")
            lastError = error
            return .empty()
        }
    }

    /// Waits for the running scan or disposal task (점검 drives the module stores this way).
    public func awaitTask() async { await task?.value }

    public func cancelScan() { task?.cancel(); session.setPaused(false); paused = false; task = nil; phase = result == nil ? .idle : .results; progress = nil }
    public func startOver() {
        session.setPaused(false); paused = false
        task?.cancel(); task = nil; result = nil; selected = []; report = nil; itemResults = []; searchText = ""
        downloadAge = nil
        incompleteOnly = false
        fileType = .all
        removalSeconds = nil
        thumbnailCache.removeAll()
        abandonPlanning()
        phase = .idle
    }

    // MARK: Selection

    public func isSelected(_ file: ClutterFile) -> Bool { selected.contains(file.id) }

    /// Selecting is refused for the last unselected member of a duplicate or similar group and for a download that may
    /// still be arriving (`canSelect`), from every tab.
    public func setSelected(_ file: ClutterFile, _ on: Bool) {
        if on {
            guard canSelect(file) else { return }
            selected.insert(file.id)
        } else {
            selected.remove(file.id)
        }
    }

    public func toggle(_ file: ClutterFile) { setSelected(file, !isSelected(file)) }

    /// Explicitly keeps this member and selects its siblings for the later confirmation sheet.
    public func keepOnly(_ file: ClutterFile) {
        guard phase == .results, let gid = file.duplicateGroup, var updated = result,
              let index = updated.duplicateGroups.firstIndex(where: { $0.id == gid }),
              updated.duplicateGroups[index].files.contains(file.id) else { return }
        updated.duplicateGroups[index].files.removeAll { $0 == file.id }
        updated.duplicateGroups[index].files.insert(file.id, at: 0)
        result = updated
        selectDuplicateCopies(in: updated.duplicateGroups[index])
    }

    /// Keeps the chosen file (initially the oldest) and selects the rest.
    /// A copy that may still be arriving is left out (`isArriving`), as everywhere else.
    public func selectDuplicateCopies(in group: DuplicateGroup) {
        selected.formUnion(selectableCopies(in: group))
        if let keeper = group.files.first { selected.remove(keeper) }
    }

    /// The members `selectDuplicateCopies` selects: every one but the keeper, less the ones that may still be arriving.
    private func selectableCopies(in group: DuplicateGroup) -> [LocationKey] {
        group.files.dropFirst().filter { key in file(key).map { !isArriving($0) } ?? false }
    }

    /// "모든 복사본 선택" and the duplicates list's header box: every group on screen (all of them unless a search
    /// filters the list) keeps its keeper and has the rest selected. Groups the search hides are left as they are.
    public func selectAllDuplicateCopies() { for g in visibleDuplicateGroups { selectDuplicateCopies(in: g) } }

    /// The header box's other half: clears every member of the groups on screen.
    public func clearDuplicateSelection() { for g in visibleDuplicateGroups { selected.subtract(g.files) } }

    /// Every copy that can be selected is, and the keeper is not (the state `selectDuplicateCopies` produces). A copy
    /// that may still be arriving does not count: it can never be selected, so the header box could never clear.
    public func copiesSelected(in group: DuplicateGroup) -> Bool {
        guard let keeper = group.files.first else { return true }
        return !selected.contains(keeper) && selectableCopies(in: group).allSatisfy(selected.contains)
    }

    /// `copiesSelected` for every group on screen.
    public var allDuplicateCopiesSelected: Bool { visibleDuplicateGroups.allSatisfy(copiesSelected(in:)) }

    /// A duplicate or similar group must keep at least one member: the last unselected member cannot be selected. A
    /// download that may still be arriving (or anything inside one) cannot be selected at all.
    public func canSelect(_ file: ClutterFile) -> Bool {
        if isArriving(file) { return false }
        if let gid = file.duplicateGroup, let group = groupIndex[gid], isLastUnselected(file, of: group.files) { return false }
        if let gid = file.similarGroup, let group = similarIndex[gid], isLastUnselected(file, of: group.files) { return false }
        return true
    }

    private func isLastUnselected(_ file: ClutterFile, of members: [LocationKey]) -> Bool {
        let unselected = members.filter { !selected.contains($0) }
        return unselected.count == 1 && unselected.first == file.id
    }

    /// Why a row cannot be picked right now, if it cannot (the table's lock tooltip and VoiceOver hint).
    public func lockReason(_ file: ClutterFile) -> String? {
        ClutterCopy.lockedReason(lastCopy: !isSelected(file) && !canSelect(file) && !isArriving(file),
                                 cloud: file.candidate.cloud != .local, arriving: isArriving(file))
    }

    public func group(of file: ClutterFile) -> DuplicateGroup? {
        file.duplicateGroup.flatMap { groupIndex[$0] }
    }

    /// The first (oldest) member of its duplicate group: the copy "복사본 선택" keeps.
    public func isKeeper(_ file: ClutterFile) -> Bool { group(of: file)?.files.first == file.id }

    public func clearSelection() { selected = [] }

    public var selectedCandidates: [Candidate] {
        let keys = effectiveSelection
        return result?.files.filter { keys.contains($0.id) }.map(\.candidate) ?? []
    }

    // MARK: Row actions (context menu, toolbar)

    public func revealInFinder(_ files: [ClutterFile]) async {
        guard !files.isEmpty else { return }
        await services.workspace.revealInFinder(files.map { URL(filePath: $0.candidate.path) })
    }

    /// Adds path rules for the files (Settings › 무시 목록) and takes them out of this result. Returns false when the
    /// ignore list could not be written (fail closed: the rows stay).
    @discardableResult
    public func ignore(_ files: [ClutterFile]) async -> Bool {
        guard !files.isEmpty else { return true }
        do {
            try await services.ignoreList.add(files.map { IgnoreRule(addedFrom: .clutter, target: .path($0.id)) })
        } catch {
            return false
        }
        drop(Set(files.map(\.id)))
        return true
    }

    /// Space / "훑어보기": Quick Look of the highlighted rows.
    public func quickLook(_ files: [ClutterFile]) async {
        guard !files.isEmpty else { return }
        await services.workspace.quickLook(files.map { URL(filePath: $0.candidate.path) })
    }

    // MARK: Remove

    public func plan() async -> DisposalPlan { await plan(for: selected) }

    /// The dry run for these files of the result (the selection at the moment it was asked for). An item inside a
    /// folder that is also asked for goes with the folder, once (`effectiveSelection`).
    private func plan(for keys: Set<LocationKey>) async -> DisposalPlan {
        let index = fileIndex
        // A file that may still be arriving never reaches a plan, however it got selected.
        let settled = keys.filter { key in index[key].map { !isArriving($0) } ?? false }
        let wanted = Self.outermost(settled, path: { index[$0]?.candidate.path })
        let candidates = result?.files.filter { wanted.contains($0.id) }.map(\.candidate) ?? []
        let snapshot = result
        var plan = await services.disposal.plan(candidates, module: .clutter, settings: DisposalSettings(alwaysTrash: true))
        if let snapshot { plan.protectCopies(in: snapshot) }
        return plan
    }

    /// The plan waiting in the confirm sheet; nothing moves until the user confirms it there.
    var pending: ClutterPendingPlan?

    /// "휴지통으로 옮기기": the dry run first, into the sheet. A second press while it runs is ignored. The table stays
    /// live meanwhile: a selection changed while the dry run works (a checkbox, 선택 해제) is planned again, so the
    /// sheet always lists exactly what is selected when it opens, and a selection emptied meanwhile opens no sheet.
    func requestPlan() {
        guard selectedCount > 0, !isPlanning else { return }
        let token = beginPlanning()
        let first = selected
        Task {
            var asked = first
            var latest = await self.plan(for: asked)
            while token == planningToken, selected != asked, !selected.isEmpty {
                asked = selected
                latest = await self.plan(for: asked)
            }
            // The user may have left the review meanwhile (처음으로, a new scan, another module): no sheet for a list
            // that is gone, and no sheet waiting for them when they come back.
            guard endPlanning(token), phase == .results, !selected.isEmpty else { return }
            pending = ClutterPendingPlan(plan: latest)
        }
    }

    /// Drops the dry run in flight, if any, and the plan waiting for the sheet: the screen went away (another module)
    /// or the list it was made from did (a new scan, 처음으로). Nothing moves without a confirm, so nothing is lost.
    func abandonPlanning() {
        planningToken &+= 1
        isPlanning = false
        showsPlanning = false
        retryingID = nil
        pending = nil
    }

    private func beginPlanning() -> Int {
        planningToken &+= 1
        let token = planningToken
        isPlanning = true
        Task {
            try? await Task.sleep(for: Self.planningNoticeDelay)
            // Only this dry run's notice: a later one has its own token, so this sleeper never flags it early.
            if token == planningToken, isPlanning { showsPlanning = true }
        }
        return token
    }

    /// Ends the dry run `token` started. False when it is no longer the one the store waits for (then it touches
    /// nothing: the newer state owns the planning flags).
    private func endPlanning(_ token: Int) -> Bool {
        guard token == planningToken else { return false }
        planningToken &+= 1
        isPlanning = false
        showsPlanning = false
        retryingID = nil
        return true
    }

    /// The sheet's confirm: runs exactly the plan it showed.
    func confirmPending() {
        guard let pending else { return }
        self.pending = nil
        remove(pending.plan, merging: pending.merging)
    }

    /// Done screen "다시 시도" is offered only where trying again can work: something had the file open, the plan
    /// went stale, or the move itself failed. Never for a file that is gone, changed, ignored or iCloud-synced.
    func canRetry(_ r: DisposalItemResult) -> Bool {
        guard r.outcome != .trashed, r.outcome != .removed, fileIndex[r.id] != nil else {
            return false
        }
        switch r.failure {
        case .refused(let refusal)?:
            switch refusal {
            case .busy, .ownerRunning, .planExpired: return true
            default: return false
            }
        case .error?, .partial?, nil:
            return true
        }
    }

    /// "다시 시도" on a done-screen row: a fresh dry run for that one file, still shown in the sheet first. Its
    /// result replaces the earlier one on the same done screen (`merging`). While it runs, that row says so
    /// (`retryingID`) and the other rows' buttons wait.
    func requestRetry(_ r: DisposalItemResult) {
        guard canRetry(r), !isPlanning, let file = fileIndex[r.id] else { return }
        let token = beginPlanning()
        retryingID = r.id
        Task {
            let plan = await self.plan(for: [file.id])
            guard endPlanning(token), phase == .done else { return }
            pending = ClutterPendingPlan(plan: plan, merging: true)
        }
    }

    /// Runs a confirmed plan. `merging`: a retry from the done screen; its results replace the earlier ones in the
    /// same report, so the done screen keeps telling one story.
    public func remove(_ plan: DisposalPlan, merging: Bool = false) {
        task?.cancel()
        let previousReport = merging ? report : nil
        let previousResults = merging ? (report?.results ?? itemResults) : []
        let previousSeconds = merging ? removalSeconds : nil
        removalSeconds = previousSeconds
        phase = .removing
        itemResults = []
        report = nil
        if !merging { removedSnapshot = [:] }
        removingOrder = plan.items.map(\.id)
        removingRunID = plan.runID
        for item in plan.items {
            let file = fileIndex[item.id]
            removedSnapshot[item.id] = (item.candidate.allocatedBytes, file.map(Self.primaryKind) ?? .large, item.candidate.name,
                                        item.candidate.path)
        }
        removingProgress = DisposalProgress(completed: 0, total: plan.items.count, freedBytes: 0, trashedBytes: 0)
        task = Task { [weak self] in
            guard let self else { return }
            for await event in services.disposal.execute(plan) {
                switch event {
                case .started: break
                case .progress(let p): removingProgress = p
                case .item(let r): itemResults.append(r)
                case .finished(let r):
                    if let previousReport {
                        let merged = Self.merge(previousReport, r)
                        report = merged
                        itemResults = merged.results
                    } else {
                        report = r
                    }
                    // This run's own work time; the gap since the earlier run (done screen, sheet) is not work.
                    removalSeconds = (previousSeconds ?? 0) + max(r.finishedAt.timeIntervalSince(r.startedAt), 0)
                    drop(Set(r.results.filter { $0.outcome == .removed || $0.outcome == .trashed }.map(\.id)))
                    phase = .done
                }
            }
            if phase == .removing {
                // The stream ended without its report. What this run did is still told, from its item results and
                // last progress, and a retry keeps the earlier report: the hero never drops files that were moved.
                // The unfinished run adds no time (its finish is unknown).
                let partial = DisposalReport(runID: plan.runID, module: plan.module, startedAt: plan.createdAt,
                                             finishedAt: plan.createdAt, results: Self.merge(previousResults, itemResults),
                                             freedBytes: removingProgress?.freedBytes ?? 0,
                                             trashedBytes: removingProgress?.trashedBytes ?? 0)
                let told = previousReport.map { Self.merge($0, partial) } ?? partial
                report = told
                itemResults = told.results
                drop(Set(told.results.filter { $0.outcome == .removed || $0.outcome == .trashed }.map(\.id)))
                phase = .done
            }
        }
    }

    public func backToResults() { phase = .results }

    // MARK: Private

    private func rebuildIndexes() {
        fileIndexStorage = Dictionary(result?.files.map { ($0.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        groupIndexStorage = Dictionary(result?.duplicateGroups.map { ($0.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        similarIndexStorage = Dictionary(result?.similarGroups.map { ($0.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        arrivingPathsStorage = Set(result?.files.filter { $0.download?.isLikelyActive == true }.map(\.candidate.path) ?? [])
    }
}
