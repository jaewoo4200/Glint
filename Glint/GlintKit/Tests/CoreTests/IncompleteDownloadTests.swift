import Darwin
import Foundation
@testable import GlintCore
import SQLite3
import Testing

/// Says the listed bundle IDs are running (any other answer: nothing runs).
private struct RunningStub: RunningAppsProviding {
    let running: Set<String>
    func runningOwner(matching hint: OwnerHint) async -> String? {
        hint.bundleIDs.first { running.contains($0) }
    }
}

@Suite struct IncompleteDownloadTests {
    /// The scan's clock: fixed, so no rule here depends on the wall clock or on how long the fixture took.
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hourAgo = IncompleteDownloadTests.now.addingTimeInterval(-3_600)
    private let minuteAgo = IncompleteDownloadTests.now.addingTimeInterval(-60)

    private func scan(_ fx: Fixture, running: Set<String> = [], fda: FullDiskAccessStatus = .unknown) async throws -> ClutterResult {
        let scanner = ClutterScanner(policy: SafetyPolicy(environment: fx.environment()), fullDiskAccess: { fda },
                                     now: { IncompleteDownloadTests.now }, runningApps: RunningStub(running: running))
        var result: ClutterResult?
        for await event in scanner.scan(ClutterRequest(roots: [.clutter(.downloads)], findDuplicates: false, ignore: .empty())) {
            if case .finished(let value) = event { result = value }
        }
        return try #require(result)
    }

    private func age(_ url: URL, to date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private func plist(_ object: Any, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0).write(to: url)
    }

    /// A Safari `.download` bundle holding the partial file and its Info.plist (progress as integers).
    @discardableResult
    private func safariBundle(_ fx: Fixture, name: String, soFar: Int64?, total: Int64?) throws -> URL {
        let bundle = try fx.dir("home/Downloads/\(name).download")
        try fx.file("home/Downloads/\(name).download/\(name)", bytes: 4_000)
        if let soFar, let total {
            try plist(["DownloadEntryProgressBytesSoFar": soFar, "DownloadEntryProgressTotalToLoad": total],
                      at: bundle.appending(path: "Info.plist"))
        }
        return bundle
    }

    private func ageTree(_ url: URL) throws {
        for case let child as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) ?? .init() {
            try age(child, to: hourAgo)
        }
        try age(url, to: hourAgo)
    }

    @Test func eachBrowserSuffixIsListedAsAnIncompleteDownload() async throws {
        let fx = try Fixture()
        try age(fx.file("home/Downloads/movie.mp4.crdownload", bytes: 6_000), to: hourAgo)
        try age(fx.file("home/Downloads/linux.iso.part", bytes: 5_000), to: hourAgo)
        try ageTree(safariBundle(fx, name: "tool.dmg", soFar: 1_200, total: 4_800))
        try age(fx.file("home/Downloads/report.pdf", bytes: 3_000), to: hourAgo)

        let result = try await scan(fx)

        let byName = Dictionary(uniqueKeysWithValues: result.files.map { ($0.candidate.name, $0) })
        let chromium = try #require(byName["movie.mp4.crdownload"]?.download)
        #expect(chromium.browser == .chromiumFamily && chromium.receivedBytes == 6_000 && chromium.totalBytes == nil)
        let firefox = try #require(byName["linux.iso.part"]?.download)
        #expect(firefox.browser == .firefox && firefox.receivedBytes == 5_000)
        let safari = try #require(byName["tool.dmg.download"]?.download)
        #expect(safari.browser == .safari && safari.receivedBytes == 1_200 && safari.totalBytes == 4_800)
        #expect(safari.fraction == 0.25)
        #expect([chromium, firefox, safari].allSatisfy { !$0.isLikelyActive && !$0.isConfirmedByBrowser })
        #expect(result.incompleteDownloads.count == 3)
        #expect(result.incompleteDownloads.allSatisfy { $0.kinds == [.download, .incompleteDownload] })
        #expect(byName["report.pdf"]?.kinds == [.download] && byName["report.pdf"]?.download == nil)
        // Listed, not found.
        #expect(result.foundBytes == 0 && result.foundCount == 0 && result.isClean)
    }

    @Test func aRecentChangeOrARunningOwnerMarksTheDownloadAsLikelyActive() async throws {
        let fx = try Fixture()
        try age(fx.file("home/Downloads/fresh.zip.crdownload", bytes: 2_000), to: minuteAgo)
        try age(fx.file("home/Downloads/stale.zip.part", bytes: 2_000), to: hourAgo)
        try age(fx.file("home/Downloads/stale.zip.crdownload", bytes: 2_000), to: hourAgo)

        let idle = try await scan(fx)
        let firefoxRunning = try await scan(fx, running: ["org.mozilla.firefox"])
        let braveRunning = try await scan(fx, running: ["com.brave.Browser"])

        func active(_ result: ClutterResult, _ name: String) -> Bool? {
            result.files.first { $0.candidate.name == name }?.download?.isLikelyActive
        }
        #expect(active(idle, "fresh.zip.crdownload") == true)
        #expect(active(idle, "stale.zip.part") == false && active(idle, "stale.zip.crdownload") == false)
        #expect(active(firefoxRunning, "stale.zip.part") == true && active(firefoxRunning, "stale.zip.crdownload") == false)
        // An unattributed .crdownload may belong to any Chromium browser.
        #expect(active(braveRunning, "stale.zip.crdownload") == true && active(braveRunning, "stale.zip.part") == false)
    }

    @Test func chromiumHistoryNamesTheBrowserAndTheTotalWithoutChangingTheDatabase() async throws {
        let fx = try Fixture()
        let partial = try fx.file("home/Downloads/Unconfirmed 4821.crdownload", bytes: 3_000)
        try age(partial, to: hourAgo)
        let profile = try fx.dir("home/Library/Application Support/Google/Chrome/Profile 1")
        let history = profile.appending(path: "History")
        try makeHistory(at: history, rows: [
            (fx.canonicalRoot + "/home/Downloads/Unconfirmed 4821.crdownload", 2_500, 10_000, 4),
            (fx.canonicalRoot + "/home/Downloads/gone.crdownload", 1, 2, 0),
        ])
        let before = try Data(contentsOf: history)
        let beforeNames = try FileManager.default.contentsOfDirectory(atPath: profile.path).sorted()

        let result = try await scan(fx)

        let info = try #require(result.files.first { $0.candidate.name == "Unconfirmed 4821.crdownload" }?.download)
        #expect(info.browser == .chrome && info.isConfirmedByBrowser)
        #expect(info.receivedBytes == 2_500 && info.totalBytes == 10_000)
        #expect(try Data(contentsOf: history) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: profile.path).sorted() == beforeNames)
    }

    @Test func safariDownloadsPlistIsReadOnlyWithFullDiskAccessAndOnlyForDirectParentBundles() async throws {
        let fx = try Fixture()
        let bundle = try safariBundle(fx, name: "big.zip", soFar: nil, total: nil)
        try ageTree(bundle)
        let other = try safariBundle(fx, name: "done.zip", soFar: nil, total: nil)
        try ageTree(other)
        let downloads = fx.canonicalRoot + "/home/Downloads"
        try plist(["DownloadHistory": [
            ["DownloadEntryPath": downloads + "/big.zip.download/big.zip",
             "DownloadEntryProgressBytesSoFar": 700, "DownloadEntryProgressTotalToLoad": 9_000],
            // Finished (equal integers): not a partial download whatever the bundle says.
            ["DownloadEntryPath": downloads + "/done.zip.download/done.zip",
             "DownloadEntryProgressBytesSoFar": 50, "DownloadEntryProgressTotalToLoad": 50],
            // Not the bundle's direct child: ignored.
            ["DownloadEntryPath": downloads + "/big.zip.download/inner/big.zip",
             "DownloadEntryProgressBytesSoFar": 1, "DownloadEntryProgressTotalToLoad": 2],
        ]], at: fx.root.appending(path: "home/Library/Safari/Downloads.plist"))

        let granted = try await scan(fx, fda: .granted)
        let denied = try await scan(fx, fda: .denied)

        func info(_ result: ClutterResult, _ name: String) -> IncompleteDownload? {
            result.files.first { $0.candidate.name == name }?.download
        }
        let confirmed = try #require(info(granted, "big.zip.download"))
        #expect(confirmed.isConfirmedByBrowser && confirmed.receivedBytes == 700 && confirmed.totalBytes == 9_000)
        #expect(info(granted, "done.zip.download")?.isConfirmedByBrowser == false)
        let unread = try #require(info(denied, "big.zip.download"))
        #expect(!unread.isConfirmedByBrowser && unread.totalBytes == nil && unread.receivedBytes > 0)
    }

    @Test func activityRuleCoversTheWindowAndTheChromiumFamily() {
        let now = Self.now
        #expect(IncompleteDownloadRules.isLikelyActive(browser: .safari, running: [], modifiedAt: now.addingTimeInterval(-599), now: now))
        #expect(!IncompleteDownloadRules.isLikelyActive(browser: .safari, running: [], modifiedAt: now.addingTimeInterval(-601), now: now))
        #expect(IncompleteDownloadRules.isLikelyActive(browser: .chromiumFamily, running: [.edge], modifiedAt: .distantPast, now: now))
        #expect(!IncompleteDownloadRules.isLikelyActive(browser: .chrome, running: [.edge], modifiedAt: .distantPast, now: now))
        #expect(IncompleteDownloadRules.browser(forName: "a.CRDOWNLOAD", isDirectory: false) == .chromiumFamily)
        #expect(IncompleteDownloadRules.browser(forName: "a.part", isDirectory: true) == nil)
        #expect(IncompleteDownloadRules.browser(forName: "a.download", isDirectory: false) == nil)
        #expect(IncompleteDownloadRules.browser(forName: "a.download", isDirectory: true) == .safari)
    }

    @Test func chromiumRowsAreBoundedAndTheirByteCountsNeverNegative() throws {
        // Arrange
        let fx = try Fixture()
        let history = try fx.dir("home/History").appending(path: "History")
        let downloads = fx.canonicalRoot + "/home/Downloads/"
        var rows: [(String, Int64, Int64, Int32)] = [(downloads + "negative.crdownload", -5, 10, 4)]
        rows.append((downloads + String(repeating: "x", count: Int(PATH_MAX)) + ".crdownload", 1, 2, 0))
        rows += (0..<(ChromiumHistory.maxRows + 5)).map { (downloads + "bulk-\($0).crdownload", 1, 2, 0) }
        try makeHistory(at: history, rows: rows)
        // Act
        let read = ChromiumHistory.rows(history.path, browser: .chrome)
        // Assert
        #expect(read.count == ChromiumHistory.maxRows)
        let paths = Set(read.map { ($0.0 as NSString).lastPathComponent })
        #expect(paths.contains("bulk-\(ChromiumHistory.maxRows + 4).crdownload"))    // the newest rows are kept
        #expect(!paths.contains("negative.crdownload"))
        #expect(read.allSatisfy { $0.0.utf8.count <= Int(PATH_MAX) && $0.1.receivedBytes >= 0 })
        let few = ChromiumHistory.rows(try smallHistory(fx), browser: .chrome)
        #expect(few.map(\.1.receivedBytes) == [0])
    }

    @Test func aChromiumHistoryThatCannotBeQueriedGivesNoRows() throws {
        let fx = try Fixture()
        let url = try fx.file("home/Other/History", bytes: 4_000, fill: 0x33)
        #expect(ChromiumHistory.rows(url.path, browser: .edge).isEmpty)
    }

    @Test func safariByteCountsNeverGoNegative() {
        let record = SafariDownloads.record(["DownloadEntryProgressBytesSoFar": -3, "DownloadEntryProgressTotalToLoad": 10])
        #expect(record?.receivedBytes == 0 && record?.totalBytes == 10)
    }

    private func smallHistory(_ fx: Fixture) throws -> String {
        let url = try fx.dir("home/Small").appending(path: "History")
        try makeHistory(at: url, rows: [(fx.canonicalRoot + "/home/Downloads/n.crdownload", -7, 10, 0)])
        return url.path
    }

    /// A Chromium-shaped `History` with the columns Glint reads.
    private func makeHistory(at url: URL, rows: [(String, Int64, Int64, Int32)]) throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let create = """
            CREATE TABLE downloads (id INTEGER PRIMARY KEY, current_path TEXT, target_path TEXT, received_bytes INTEGER,
                                    total_bytes INTEGER, state INTEGER, interrupt_reason INTEGER);
            """
        #expect(sqlite3_exec(db, create, nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK)
        defer { sqlite3_exec(db, "COMMIT", nil, nil, nil) }
        for (path, received, total, state) in rows {
            let target = String(path.dropLast(".crdownload".count))
            let sql = "INSERT INTO downloads (current_path, target_path, received_bytes, total_bytes, state, interrupt_reason) "
                + "VALUES ('\(path)', '\(target)', \(received), \(total), \(state), 0);"
            #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
    }
}
