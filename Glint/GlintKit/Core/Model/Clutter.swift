// GlintCore model · Clutter: large & old files, duplicate groups, similar-image groups and the Downloads review.
import Foundation

public struct ClutterRequest: Sendable {
    /// Opt-in. Home-level files and these six subtrees still receive every content check.
    public static let commonFolders: Set<String> = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]
    public var focusCommonFolders = false
    public var skipBuildFolders = false
    public var session: ClutterSession?
    public var roots: [RootKind]                 // .clutter(.home) for now
    public var largeThreshold: ByteCount         // files at or above are "large"
    public var oldThreshold: Duration            // creation, modification and recorded access must all predate the cutoff
    public var oldMinimumBytes: ByteCount        // old files below this are ignored (millions of tiny old files)
    public var duplicateMinimumBytes: ByteCount  // duplicate candidates start at this size
    public var findDuplicates: Bool
    public var ignore: IgnoreMatcher
    public var excludedComponentSuffixes: [String]   // packages and libraries never entered
    /// Similar images: perceptual hashes compared by Hamming distance (at most `similarMaxDistance` of 64 bits).
    public var findSimilarImages: Bool
    public var similarMaxDistance: Int
    public var similarMinimumBytes: ByteCount        // image files below this are never decoded
    public var similarMinimumShortSide: Int          // pixels, after EXIF orientation
    public var similarImageLimit: Int                // candidates beyond this are not compared (`similarImagesNotCompared`)

    public static let defaultSimilarMaxDistance = 6
    public static let defaultSimilarMinimumBytes: ByteCount = 64 * 1024
    public static let defaultSimilarMinimumShortSide = 128
    public static let defaultSimilarImageLimit = 20_000

    public init(roots: [RootKind] = [.clutter(.home)], largeThreshold: ByteCount = 100 * 1024 * 1024,
                oldThreshold: Duration = .seconds(365 * 86_400), oldMinimumBytes: ByteCount = 10 * 1024 * 1024,
                duplicateMinimumBytes: ByteCount = 1024 * 1024, findDuplicates: Bool = true, ignore: IgnoreMatcher,
                excludedComponentSuffixes: [String] = [".app", ".framework", ".photoslibrary", ".musiclibrary",
                                                       ".xcodeproj", ".git", ".bundle", ".kext", ".sparsebundle"],
                findSimilarImages: Bool = true, similarMaxDistance: Int = ClutterRequest.defaultSimilarMaxDistance,
                similarMinimumBytes: ByteCount = ClutterRequest.defaultSimilarMinimumBytes,
                similarMinimumShortSide: Int = ClutterRequest.defaultSimilarMinimumShortSide,
                similarImageLimit: Int = ClutterRequest.defaultSimilarImageLimit) {
        self.roots = roots
        self.largeThreshold = largeThreshold
        self.oldThreshold = oldThreshold
        self.oldMinimumBytes = oldMinimumBytes
        self.duplicateMinimumBytes = duplicateMinimumBytes
        self.findDuplicates = findDuplicates
        self.ignore = ignore
        self.excludedComponentSuffixes = excludedComponentSuffixes
        self.findSimilarImages = findSimilarImages
        self.similarMaxDistance = similarMaxDistance
        self.similarMinimumBytes = similarMinimumBytes
        self.similarMinimumShortSide = similarMinimumShortSide
        self.similarImageLimit = similarImageLimit
    }
}

/// `download`: a top-level item of ~/Downloads (a folder or package counts as one item), listed whatever its size
/// or age so the user can review what arrived there (research/DECISIONS.md D7-3).
/// `similarImage`: a member of a `SimilarImageGroup`. `incompleteDownload`: a `download` row that is a browser's
/// unfinished download (`ClutterFile.download`). Both are listed, not found: `foundBytes`, `foundCount` and `isClean`
/// never count them.
public enum ClutterKind: String, Codable, Sendable, Hashable { case large, old, duplicate, download, similarImage, incompleteDownload }

/// Who left an unfinished download in ~/Downloads. `chromiumFamily`: a `.crdownload` no browser history names.
public enum DownloadBrowser: String, Codable, Sendable, Hashable, CaseIterable {
    case chrome, chromium, edge, brave, vivaldi, arc, chromiumFamily, firefox, safari

    /// The apps whose running process may still be writing the file.
    public var bundleIDs: [BundleID] {
        switch self {
        case .chrome: ["com.google.Chrome"]
        case .chromium: ["org.chromium.Chromium"]
        case .edge: ["com.microsoft.edgemac"]
        case .brave: ["com.brave.Browser"]
        case .vivaldi: ["com.vivaldi.Vivaldi"]
        case .arc: ["company.thebrowser.Browser"]
        case .chromiumFamily: Self.chromiumBrowsers.flatMap(\.bundleIDs)
        case .firefox: ["org.mozilla.firefox"]
        case .safari: ["com.apple.Safari"]
        }
    }

    /// The Chromium browsers whose `History` database Glint reads (read-only), each with its data folder.
    public static let chromiumBrowsers: [DownloadBrowser] = [.chrome, .chromium, .edge, .brave, .vivaldi, .arc]
}

/// An unfinished browser download. `receivedBytes` is what is on disk (or what the browser's record says), and
/// `totalBytes` is known only when the browser recorded it.
public struct IncompleteDownload: Sendable, Hashable {
    public var browser: DownloadBrowser
    public var receivedBytes: ByteCount
    public var totalBytes: ByteCount?
    /// The owning browser is running, or the item changed within `IncompleteDownload.activeWindow` of the scan.
    /// The screen never lets the user pick such a row.
    public var isLikelyActive: Bool
    /// A browser record (Chromium `History`, Safari `Downloads.plist`) names this item as unfinished.
    public var isConfirmedByBrowser: Bool

    public static let activeWindow: Duration = .seconds(10 * 60)

    public init(browser: DownloadBrowser, receivedBytes: ByteCount, totalBytes: ByteCount? = nil,
                isLikelyActive: Bool, isConfirmedByBrowser: Bool = false) {
        self.browser = browser
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.isLikelyActive = isLikelyActive
        self.isConfirmedByBrowser = isConfirmedByBrowser
    }

    /// 0...1 when the total is known and positive.
    public var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(receivedBytes) / Double(totalBytes)))
    }
}

public struct ClutterFile: Sendable, Identifiable, Hashable {
    public var id: LocationKey { candidate.id }
    public var candidate: Candidate
    public var kinds: Set<ClutterKind>
    public var modifiedAt: Date
    public var accessedAt: Date?
    /// Birth time: when the item arrived (the age a Downloads row shows). nil for rows from the home walk.
    public var addedAt: Date?
    public var duplicateGroup: Int?             // index into ClutterResult.duplicateGroups
    public var similarGroup: Int?               // index into ClutterResult.similarGroups
    public var download: IncompleteDownload?    // set exactly when `kinds` holds `.incompleteDownload`

    public init(candidate: Candidate, kinds: Set<ClutterKind>, modifiedAt: Date, accessedAt: Date? = nil,
                addedAt: Date? = nil, duplicateGroup: Int? = nil, similarGroup: Int? = nil,
                download: IncompleteDownload? = nil) {
        self.candidate = candidate
        self.kinds = kinds
        self.modifiedAt = modifiedAt
        self.accessedAt = accessedAt
        self.addedAt = addedAt
        self.duplicateGroup = duplicateGroup
        self.similarGroup = similarGroup
        self.download = download
    }
}

public struct DuplicateGroup: Sendable, Identifiable, Hashable {
    public var id: Int
    public var bytesEach: ByteCount             // logical content length; allocation can differ by member
    public var allocatedBytesByFile: [LocationKey: ByteCount]
    public var files: [LocationKey]             // the group's members, oldest first (the keeper is the first)
    public var digest: String                   // SHA-256 hex

    public init(id: Int, bytesEach: ByteCount, files: [LocationKey], digest: String, allocatedBytesByFile: [LocationKey: ByteCount] = [:]) {
        self.id = id
        self.bytesEach = bytesEach
        self.files = files
        self.digest = digest
        self.allocatedBytesByFile = allocatedBytesByFile
    }

    public func allocatedBytes(for key: LocationKey) -> ByteCount { allocatedBytesByFile[key] ?? bytesEach }
    public var reclaimableBytes: ByteCount { files.dropFirst().reduce(0) { $0 + allocatedBytes(for: $1) } }
}

/// Pixel size as the image is shown (EXIF orientation applied).
public struct ImageDimensions: Sendable, Hashable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var pixelCount: Int { width * height }
}

/// Images that look alike (perceptual hash within the request's distance, aspect ratios within 4 %). The first
/// file is the suggested keeper: most pixels, then largest file, then oldest. Nothing in a group is preselected.
public struct SimilarImageGroup: Sendable, Identifiable, Hashable {
    public var id: Int
    public var files: [LocationKey]             // keeper first
    public var maxDistance: Int                 // largest Hamming distance between two members
    public var dimensionsByFile: [LocationKey: ImageDimensions]
    public var allocatedBytesByFile: [LocationKey: ByteCount]

    public init(id: Int, files: [LocationKey], maxDistance: Int, dimensionsByFile: [LocationKey: ImageDimensions] = [:],
                allocatedBytesByFile: [LocationKey: ByteCount] = [:]) {
        self.id = id
        self.files = files
        self.maxDistance = maxDistance
        self.dimensionsByFile = dimensionsByFile
        self.allocatedBytesByFile = allocatedBytesByFile
    }

    public var keeper: LocationKey? { files.first }
    /// What removing every member but the keeper would free (listed, never part of `foundBytes`).
    public var reclaimableBytes: ByteCount { files.dropFirst().reduce(0) { $0 + (allocatedBytesByFile[$1] ?? 0) } }
}

public struct ClutterProgress: Sendable, Hashable {
    public var phase: Phase
    public var filesSeen: Int
    public var largeFound: Int
    public var oldFound: Int
    public var duplicateCandidates: Int
    public var downloadsFound: Int
    public var currentPath: String?
    /// Full-content digests finished so far (never decreases during a scan).
    public var filesHashed: Int
    /// Sampling removes mismatches. Only candidates still tied need full-content digests.
    public enum DuplicatePass: Sendable, Hashable {
        case samples(Int, of: Int)
        case full(Int, of: Int)
    }
    public var duplicatePass: DuplicatePass?
    /// Image candidates found by the walk, and how many of them have been fingerprinted (never decreases).
    public var imageCandidates: Int
    public var imagesCompared: Int

    /// `comparingImages`: decoding and fingerprinting image candidates, after the duplicate check.
    public enum Phase: String, Sendable, Hashable { case walking, hashing, comparingImages, done }

    public init(phase: Phase, filesSeen: Int, largeFound: Int, oldFound: Int, duplicateCandidates: Int,
                downloadsFound: Int = 0, currentPath: String? = nil, filesHashed: Int = 0, imageCandidates: Int = 0,
                imagesCompared: Int = 0, duplicatePass: DuplicatePass? = nil) {
        self.phase = phase
        self.filesSeen = filesSeen
        self.largeFound = largeFound
        self.oldFound = oldFound
        self.duplicateCandidates = duplicateCandidates
        self.downloadsFound = downloadsFound
        self.currentPath = currentPath
        self.filesHashed = filesHashed
        self.duplicatePass = duplicatePass
        self.imageCandidates = imageCandidates
        self.imagesCompared = imagesCompared
    }
}

public struct ClutterResult: Sendable, Hashable {
    public var files: [ClutterFile]
    public var duplicateGroups: [DuplicateGroup]
    public var similarGroups: [SimilarImageGroup]
    /// Image candidates beyond `ClutterRequest.similarImageLimit`: never decoded or compared (not an error).
    public var similarImagesNotCompared: Int
    /// Image candidates that were compared but could not be read (failed, changed while read) or decoded: not grouped.
    public var similarImagesUnreadable: Int
    public var issues: ScanIssues
    public var refused: [RefusedItem]
    public var startedAt: Date
    public var finishedAt: Date
    public var cancelled: Bool

    public init(files: [ClutterFile], duplicateGroups: [DuplicateGroup], issues: ScanIssues, refused: [RefusedItem],
                startedAt: Date, finishedAt: Date, cancelled: Bool, similarGroups: [SimilarImageGroup] = [],
                similarImagesNotCompared: Int = 0, similarImagesUnreadable: Int = 0) {
        self.files = files
        self.duplicateGroups = duplicateGroups
        self.similarGroups = similarGroups
        self.similarImagesNotCompared = similarImagesNotCompared
        self.similarImagesUnreadable = similarImagesUnreadable
        self.issues = issues
        self.refused = refused
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.cancelled = cancelled
    }

    public var largeBytes: ByteCount { files.filter { $0.kinds.contains(.large) }.reduce(0) { $0 + $1.candidate.allocatedBytes } }
    public var oldBytes: ByteCount { files.filter { $0.kinds.contains(.old) }.reduce(0) { $0 + $1.candidate.allocatedBytes } }
    public var duplicateReclaimableBytes: ByteCount { duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes } }
    public var downloadBytes: ByteCount { files.filter { $0.kinds.contains(.download) }.reduce(0) { $0 + $1.candidate.allocatedBytes } }
    /// Listed, not found: the copies beyond each similar group's keeper.
    public var similarReclaimableBytes: ByteCount { similarGroups.reduce(0) { $0 + $1.reclaimableBytes } }
    /// The Downloads rows that are a browser's unfinished download.
    public var incompleteDownloads: [ClutterFile] { files.filter { $0.kinds.contains(.incompleteDownload) } }

    /// Everything the scan found, each file counted once: a file that is both large and old adds its size once, and
    /// a duplicate copy that is also large or old is not added again. The sidebar badge, the Checkup tile and
    /// last-scans use this; the per-kind totals above are for the tabs.
    public var foundBytes: ByteCount {
        var counted: Set<LocationKey> = []
        var total: ByteCount = 0
        for file in files where !file.kinds.isDisjoint(with: [.large, .old]) {
            if counted.insert(file.id).inserted { total += file.candidate.allocatedBytes }
        }
        for group in duplicateGroups {
            for key in group.files.dropFirst() where counted.insert(key).inserted { total += group.allocatedBytes(for: key) }
        }
        return total
    }

    /// The rows behind `foundBytes`: large, old or a duplicate member. A Downloads-only row is listed, not found.
    public var foundCount: Int {
        files.filter { !$0.kinds.isDisjoint(with: [.large, .old, .duplicate]) }.count
    }

    /// The scan found nothing worth a tile: no large, old or duplicate rows (Downloads-only rows do not count).
    public var isClean: Bool { foundCount == 0 }
}

public enum ClutterEvent: Sendable {
    case progress(ClutterProgress)
    case finished(ClutterResult)
}

public protocol ClutterScanning: Sendable {
    func scan(_ request: ClutterRequest) -> AsyncStream<ClutterEvent>
}
