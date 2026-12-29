// GlintFakes · SampleData+Clutter: what the fake clutter scan needs beyond the file tree. Sample files have no
// content, so a picture's perceptual hash and pixel size, and a browser's record of an unfinished download, are
// stated here per path.
//
// Public API:
//   SampleImage                          the fingerprint ImageIO would give one sample picture
//   SampleData.imageFingerprints         path → SampleImage (a picture without one cannot be decoded)
//   SampleData.downloadRecords           path → what the browser recorded (an unfinished download without one is
//                                        attributed by its suffix only, as the live scan does)
//
// The standard sample: two similar groups in ~/Pictures (three takes of one photo, two near-identical screen
// recordings) plus an unrelated photo and a dataless one; three unfinished downloads in ~/Downloads, one per browser
// kind (Chrome .crdownload with a History row, Firefox .part, Safari .download bundle with its Info.plist).
import Foundation
import GlintCore

public struct SampleImage: Sendable, Hashable {
    public var width: Int
    public var height: Int
    public var hash: UInt64

    public init(width: Int, height: Int, hash: UInt64) {
        self.width = width
        self.height = height
        self.hash = hash
    }

    public var fingerprint: ImageFingerprint {
        ImageFingerprint(hash: hash, dimensions: ImageDimensions(width: width, height: height))
    }
}

/// A browser's record of one unfinished download (Chromium History row, Safari Info.plist or Downloads.plist).
public struct SampleDownloadRecord: Sendable, Hashable {
    public var browser: DownloadBrowser
    public var receivedBytes: ByteCount
    public var totalBytes: ByteCount?
    /// From the browser's own history (Chromium History, Safari Downloads.plist), not only the bundle's Info.plist.
    public var isFromHistory: Bool

    public init(browser: DownloadBrowser, receivedBytes: ByteCount, totalBytes: ByteCount?, isFromHistory: Bool) {
        self.browser = browser
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.isFromHistory = isFromHistory
    }
}

extension SampleData {
    private static let tripPhoto: UInt64 = 0x9A3C_5E71_0F2B_D486
    private static let screenRecording: UInt64 = 0x31F0_8C2D_E5A7_4B19
    private static let unrelatedPhoto: UInt64 = 0x6E15_B2C8_7D09_A3F4

    static func clutterWorldItems(home: String, uid: UInt32, reference: Date) -> [SampleItem] {
        func file(_ path: String, _ bytes: ByteCount, days: Double, cloud: CloudState = .local) -> SampleItem {
            SampleItem(path: home + path.dropFirst(1), kind: .file, bytes: bytes, files: 1,
                       modified: reference.addingTimeInterval(-days * 86_400), ownerUID: uid, cloud: cloud)
        }
        return [
            file("~/Pictures/여행 2026/IMG_5012.HEIC", 4_200_000, days: 34),
            file("~/Pictures/여행 2026/IMG_5012 편집본.jpg", 2_900_000, days: 33),
            file("~/Pictures/여행 2026/IMG_5012 작게.jpg", 640_000, days: 20),
            file("~/Pictures/여행 2026/IMG_5020.HEIC", 3_950_000, days: 34),
            file("~/Pictures/여행 2026/IMG_4999.HEIC", 4_150_000, days: 35, cloud: .dataless),
            file("~/Pictures/화면 기록/화면 기록 2026-10-02 오전 10.14.png", 1_850_000, days: 20),
            file("~/Pictures/화면 기록/화면 기록 2026-10-02 오전 10.15.png", 1_870_000, days: 20),
            file("~/Downloads/ubuntu-25.10-desktop-arm64.iso.crdownload", 1_310_000_000, days: 0.02),
            file("~/Downloads/dataset-2026.tar.gz.part", 420_000_000, days: 6),
            SampleItem(path: home + "/Downloads/Xcode_26.2.xip.download", kind: .directory, bytes: 2_800_000_000, files: 2,
                       modified: reference.addingTimeInterval(-3 * 86_400), ownerUID: uid),
        ]
    }

    static func standardImageFingerprints(home: String) -> [String: SampleImage] {
        [
            home + "/Pictures/여행 2026/IMG_5012.HEIC": SampleImage(width: 4032, height: 3024, hash: tripPhoto),
            home + "/Pictures/여행 2026/IMG_5012 편집본.jpg": SampleImage(width: 4032, height: 3024, hash: tripPhoto ^ 0b111),
            home + "/Pictures/여행 2026/IMG_5012 작게.jpg": SampleImage(width: 1280, height: 960, hash: tripPhoto ^ 0b1_0000_0001),
            home + "/Pictures/여행 2026/IMG_5020.HEIC": SampleImage(width: 4032, height: 3024, hash: unrelatedPhoto),
            home + "/Pictures/여행 2026/IMG_4999.HEIC": SampleImage(width: 4032, height: 3024, hash: tripPhoto),
            home + "/Pictures/화면 기록/화면 기록 2026-10-02 오전 10.14.png": SampleImage(width: 2940, height: 1912, hash: screenRecording),
            home + "/Pictures/화면 기록/화면 기록 2026-10-02 오전 10.15.png": SampleImage(width: 2940, height: 1912, hash: screenRecording ^ 0xF0),
        ]
    }

    static func standardDownloadRecords(home: String) -> [String: SampleDownloadRecord] {
        [
            home + "/Downloads/ubuntu-25.10-desktop-arm64.iso.crdownload":
                SampleDownloadRecord(browser: .chrome, receivedBytes: 1_310_000_000, totalBytes: 3_200_000_000, isFromHistory: true),
            home + "/Downloads/Xcode_26.2.xip.download":
                SampleDownloadRecord(browser: .safari, receivedBytes: 2_800_000_000, totalBytes: 9_400_000_000, isFromHistory: false),
        ]
    }
}
