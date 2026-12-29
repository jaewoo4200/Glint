// GlintCore engine · IncompleteDownloads: which top-level items of ~/Downloads are a browser's unfinished download,
// and what the browsers' own records say about them. Everything here only reads:
//   .crdownload (file)   Chromium family. Each Chromium browser's profile `History` (SQLite) is opened with
//                        `mode=ro&immutable=1` (no lock, no journal, nothing written) and its `downloads` rows whose
//                        `current_path` is that file give the browser, received and total bytes.
//   .part (file)         Firefox. Received = file length; the total is not recorded anywhere Glint reads.
//   .download (folder)   Safari. The bundle's own Info.plist carries the progress; with Full Disk Access,
//                        ~/Library/Safari/Downloads.plist confirms it when an entry's direct parent is the bundle and
//                        its byte counts (integers) differ.
// Slack and other apps' download records are not read: they do not leave partial files in ~/Downloads.
import Darwin
import Foundation
import SQLite3

public enum IncompleteDownloadRules {
    /// The browser a top-level Downloads item's suffix points at, or nil when it is not an unfinished download.
    public static func browser(forName name: String, isDirectory: Bool) -> DownloadBrowser? {
        switch ((name as NSString).pathExtension.lowercased(), isDirectory) {
        case ("crdownload", false): .chromiumFamily
        case ("part", false): .firefox
        case ("download", true): .safari
        default: nil
        }
    }

    /// The owner runs (any Chromium browser for an unattributed `.crdownload`), or the item changed within
    /// `IncompleteDownload.activeWindow` of `now` (a date after `now` counts as recent).
    public static func isLikelyActive(browser: DownloadBrowser, running: Set<DownloadBrowser>, modifiedAt: Date, now: Date) -> Bool {
        if running.contains(browser) { return true }
        if browser == .chromiumFamily, !running.isDisjoint(with: DownloadBrowser.chromiumBrowsers) { return true }
        return now.timeIntervalSince(modifiedAt) < Double(IncompleteDownload.activeWindow.components.seconds)
    }

    /// Which browsers run now, asked once per scan.
    public static func runningBrowsers(_ apps: any RunningAppsProviding) async -> Set<DownloadBrowser> {
        var running: Set<DownloadBrowser> = []
        for browser in DownloadBrowser.allCases where browser != .chromiumFamily {
            if await apps.runningOwner(matching: OwnerHint(bundleIDs: browser.bundleIDs)) != nil { running.insert(browser) }
        }
        return running
    }
}

/// What a browser's record says about one unfinished download.
struct BrowserDownloadRecord: Sendable, Hashable {
    var browser: DownloadBrowser
    var receivedBytes: Int64
    var totalBytes: Int64?
}

/// Chromium `History` databases, read-only.
enum ChromiumHistory {
    /// Data folders under ~/Library/Application Support.
    static let dataFolders: [DownloadBrowser: String] = [
        .chrome: "Google/Chrome", .chromium: "Chromium", .edge: "Microsoft Edge",
        .brave: "BraveSoftware/Brave-Browser", .vivaldi: "Vivaldi", .arc: "Arc/User Data",
    ]
    private static let maxProfiles = 64
    private static let maxDatabaseBytes: off_t = 1024 * 1024 * 1024
    /// `downloads.state`: 0 in progress, 4 interrupted (1 complete, 2 cancelled).
    private static let unfinishedStates: Set<Int32> = [0, 4]
    /// Rows read from one History at most: a huge or hostile database never fills memory during a scan.
    static let maxRows = 10_000

    /// Unfinished `.crdownload` rows of every profile of every Chromium browser, by normalized `current_path`.
    static func records(environment: EngineEnvironment) -> [String: BrowserDownloadRecord] {
        var out: [String: BrowserDownloadRecord] = [:]
        for browser in DownloadBrowser.chromiumBrowsers {
            guard let folder = dataFolders[browser] else { continue }
            let base = environment.expand("~/Library/Application Support/" + folder)
            for database in profileDatabases(in: base) {
                for (path, record) in rows(database, browser: browser) { out[path] = record }
            }
        }
        return out
    }

    private static func profileDatabases(in base: String) -> [String] {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: base) } catch {
            // A browser that is not installed has no folder: nothing to say. Any other failure is logged.
            if (error as NSError).code != NSFileReadNoSuchFileError {
                Log.scan.info("chromium profiles unreadable: \(base, privacy: .private) \(error.localizedDescription, privacy: .private)")
            }
            return []
        }
        return names.sorted().prefix(maxProfiles).compactMap { name in
            let path = base + "/" + name + "/History"
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_flags & UInt32(SF_DATALESS) == 0,
                  st.st_size <= maxDatabaseBytes else { return nil }
            return path
        }
    }

    /// The unfinished `.crdownload` rows of one History (newest `maxRows`), byte counts never below zero. A database
    /// that cannot be opened or queried (locked, another schema) gives no rows and says why in the log.
    static func rows(_ path: String, browser: DownloadBrowser) -> [(String, BrowserDownloadRecord)] {
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return [] }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2("file:" + encoded + "?mode=ro&immutable=1", &db, flags, nil) == SQLITE_OK else {
            logFailure("open", db: db, browser: browser)
            return []
        }
        let sql = "SELECT current_path, received_bytes, total_bytes, state FROM downloads "
            + "WHERE current_path LIKE '%.crdownload' ORDER BY id DESC LIMIT \(maxRows)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            logFailure("query", db: db, browser: browser)
            return []
        }
        defer { sqlite3_finalize(statement) }
        var out: [(String, BrowserDownloadRecord)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 0),
                  unfinishedStates.contains(sqlite3_column_int(statement, 3)) else { continue }
            let path = String(cString: text)
            guard path.utf8.count <= Int(PATH_MAX) else { continue }
            let total = sqlite3_column_int64(statement, 2)
            out.append((EngineEnvironment.normalized(path),
                        BrowserDownloadRecord(browser: browser, receivedBytes: max(0, sqlite3_column_int64(statement, 1)),
                                              totalBytes: total > 0 ? total : nil)))
        }
        // Read newest first so the limit keeps the recent rows; handed back oldest first, so a newer row wins.
        return out.reversed()
    }

    private static func logFailure(_ step: String, db: OpaquePointer?, browser: DownloadBrowser) {
        let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "no handle"
        Log.scan.info("chromium history \(step, privacy: .private) failed (\(browser.rawValue, privacy: .private)): \(message, privacy: .private)")
    }
}

/// Safari's records: the `.download` bundle's Info.plist and (Full Disk Access only) Downloads.plist.
enum SafariDownloads {
    static let soFarKey = "DownloadEntryProgressBytesSoFar"
    static let totalKey = "DownloadEntryProgressTotalToLoad"
    private static let maxPlistBytes = 8 * 1024 * 1024

    /// The progress a `.download` bundle records about itself.
    static func bundleProgress(bundlePath: String) -> BrowserDownloadRecord? {
        guard let data = ClutterContent.smallFile(atPath: bundlePath + "/Info.plist", maxBytes: maxPlistBytes),
              let plist = parsed(data, what: "download bundle Info.plist") else { return nil }
        return record(plist)
    }

    /// Unfinished entries of Downloads.plist, keyed by the normalized `.download` bundle path (B-1: the entry's
    /// direct parent must be the bundle, and the integer byte counts must differ).
    static func historyRecords(environment: EngineEnvironment) -> [String: BrowserDownloadRecord] {
        let path = environment.expand("~/Library/Safari/Downloads.plist")
        // An absent (or unreadable, or oversized) Downloads.plist is not news; one that does not parse is logged.
        guard let data = ClutterContent.smallFile(atPath: path, maxBytes: maxPlistBytes) else { return [:] }
        guard let plist = parsed(data, what: "Downloads.plist"),
              let entries = plist["DownloadHistory"] as? [[String: Any]] else { return [:] }
        var out: [String: BrowserDownloadRecord] = [:]
        for entry in entries {
            guard let raw = entry["DownloadEntryPath"] as? String, let record = record(entry),
                  let total = record.totalBytes, total != record.receivedBytes else { continue }
            let expanded = raw.hasPrefix("~") ? environment.expand(raw) : raw
            let parent = (expanded as NSString).deletingLastPathComponent
            guard (parent as NSString).pathExtension.lowercased() == "download" else { continue }
            out[EngineEnvironment.normalized(parent)] = record
        }
        return out
    }

    private static func parsed(_ data: Data, what: String) -> [String: Any]? {
        do {
            guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                Log.scan.info("safari \(what, privacy: .private) is not a dictionary")
                return nil
            }
            return plist
        } catch {
            Log.scan.info("safari \(what, privacy: .private) unreadable: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    /// The byte counts a record carries, received never below zero.
    static func record(_ plist: [String: Any]) -> BrowserDownloadRecord? {
        guard let soFar = (plist[soFarKey] as? NSNumber)?.int64Value else { return nil }
        let total = (plist[totalKey] as? NSNumber)?.int64Value
        return BrowserDownloadRecord(browser: .safari, receivedBytes: max(0, soFar), totalBytes: total.flatMap { $0 > 0 ? $0 : nil })
    }
}
