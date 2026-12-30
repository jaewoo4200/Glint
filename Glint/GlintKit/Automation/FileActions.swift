// Adapted from skjing123-sketch/Effi v0.1.1 · FileActions.swift (used with permission).
import AppKit
import GlintAutomationCore
import enum GlintCore.AutomationTrash

extension AutomationModel {
    func chooseFolder(forSorting: Bool) {
        let panel = NSOpenPanel()
        panel.title = forSorting ? automationText("분류할 폴더 선택", "Choose folder to organize") : automationText("설치 파일을 찾을 폴더 선택", "Choose installer folder")
        panel.prompt = automationText("이 폴더 선택", "Choose This Folder")
        panel.message = forSorting ? automationText("이 폴더 바로 아래의 파일만 분류합니다. 처음에는 미리보기만 표시합니다.", "Only top-level files are organized. Start with a preview.")
            : automationText("홈 폴더 안에서 다운로드한 설치 파일을 보관하는 폴더를 선택하세요.", "Select a folder inside your home directory that contains downloaded installers.")
        panel.directoryURL = forSorting ? preferences.root ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            : preferences.downloads ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url, busy == nil else { return }
        if forSorting {
            preferences.autoSort = false
            preferences.root = url
            preferences.rootIdentity = identity(url)
            files = []
            filesChecked = nil
        } else {
            preferences.downloads = url
            installers = []
            installersChecked = nil
        }
        refresh()
    }

    func identity(_ root: URL) -> String? {
        var s = stat()
        guard lstat(root.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { return nil }
        return "\(s.st_dev).\(s.st_ino).\(s.st_birthtimespec.tv_sec).\(s.st_birthtimespec.tv_nsec)"
    }

    private func fileAllowed(_ url: URL) -> Bool {
        guard !exclusions.isIgnored(path: url.path) else { return false }
        if docs.contains(where: { $0.url?.standardizedFileURL.path.caseInsensitiveCompare(url.path) == .orderedSame ||
            ($0.url == nil && $0.name.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame) }) { return false }
        // If an editor is running but can't be inspected, leave its document formats in place.
        let formats: [String: Set<String>] = [
            "com.apple.TextEdit": ["txt", "rtf", "doc", "docx", "odt"],
            "com.microsoft.Word": ["doc", "docx", "docm", "dotx", "rtf", "odt"],
            "com.microsoft.Excel": ["xls", "xlsx", "xlsb", "xlsm", "csv"],
            "com.microsoft.Powerpoint": ["ppt", "pptx", "pptm", "ppsx"],
            "com.apple.Pages": ["pages", "doc", "docx", "rtf", "txt"],
            "com.apple.Keynote": ["key", "ppt", "pptx"],
            "com.apple.Numbers": ["numbers", "xls", "xlsx", "csv"],
            "org.libreoffice.script": ["doc", "docx", "odt", "ppt", "pptx", "xls", "xlsx", "csv"],
            "com.apple.Preview": ["pdf", "png", "jpg", "jpeg", "heic", "tiff"]
        ]
        let ext = url.pathExtension.lowercased()
        for app in apps where !monitored.contains(app.id) {
            if formats[app.bundle]?.contains(ext) == true { return false }
            if app.bundle.lowercased().contains("hancom") && ["hwp", "hwpx"].contains(ext) { return false }
        }
        return true
    }

    func readFiles(automatic: Bool = false) async {
        guard let root = preferences.root else { return }
        lastFileCheck = now
        let previous = stablePreview
        guard await refreshExclusions(automatic: automatic) else {
            files = []
            stablePreview = [:]
            return
        }
        guard let expected = preferences.rootIdentity, identity(root) == expected else {
            files = []
            filesChecked = nil
            preferences.autoSort = false
            issue(automationText("분류 중지", "Sorting stopped"), automationText("폴더가 변경되었거나 접근할 수 없습니다. 경로를 다시 선택하세요.", "The folder changed or is inaccessible. Choose it again."), automatic: automatic)
            return
        }
        do {
            let results = try await Task.detached(priority: .utility) { try Organizer().preview(root: root) }.value
            guard root == preferences.root else { return }
            files = results.filter { fileAllowed($0.source) && !exclusions.isIgnored(path: $0.destination.path) }
            protectedCount = results.count - files.count
            filesChecked = Date()
            if automatic, preferences.autoSort, !preferences.paused, !suspended {
                stablePreview = Dictionary(files.map { ($0.source, $0) }, uniquingKeysWith: { a, _ in a })
                let ready = files.filter { previous[$0.source] == $0 }.prefix(25)
                if !ready.isEmpty { await moveFiles(Array(ready), automatic: true) }
            }
        } catch {
            files = []
            filesChecked = nil
            preferences.autoSort = false
            issue(automationText("분류 미리보기 실패", "Preview failed"), error.localizedDescription, automatic: automatic)
        }
    }

    func moveFiles(_ items: [OrganizationItem], automatic: Bool) async {
        guard let root = preferences.root, !items.isEmpty, items.count <= (automatic ? 25 : 100),
              await refreshExclusions(automatic: automatic),
              let rootID = preferences.rootIdentity, identity(root) == rootID else { return }
        if !automatic { await readApps() }
        guard !journalBlocked, beginMutation() else { return }
        defer { onBusy(false) }
        let selected = items.filter { fileAllowed($0.source) }
        let previousBatches = undoBatches
        let batchDate = Date()
        var results = [MoveResult]()
        for item in selected {
            guard !suspended, preferences.root == root, identity(root) == rootID else { break }
            if automatic && (preferences.paused || !preferences.autoSort) { break }
            guard await refreshExclusions(automatic: automatic), !suspended else { break }
            if automatic && (preferences.paused || !preferences.autoSort) { break }
            guard fileAllowed(item.source), !exclusions.isIgnored(path: item.destination.path) else { continue }
            guard await checkpoint(undoBatches, pending: PendingOrganization(item), date: batchDate) else { break }
            guard !suspended, !automatic || (preferences.autoSort && !preferences.paused) else {
                _ = await checkpoint(undoBatches)
                break
            }
            let outcome = await Task.detached(priority: .utility) { Organizer().move([item], root: root) }.value
            results += outcome
            if let moved = outcome.first, moved.success, !moved.canUndo {
                blockJournal()
                break
            }
            if outcome.first?.success == true {
                let batch = UndoBatch(root: root, date: batchDate, moves: results.filter(\.success))
                undoBatches = Array((previousBatches + [batch]).suffix(20))
            }
            guard await checkpoint(undoBatches) else { break }
        }
        guard !journalBlocked else { return }
        let done = results.filter(\.success)
        showResults(automatic ? automationText("자동 분류", "Automatic sorting") : automationText("파일 분류", "Organize files"), success: done.count, total: items.count,
                    error: results.first(where: { !$0.success })?.message, automatic: automatic)
        await readFiles(automatic: false)
    }

    func undo(batchID: UUID? = nil, only fileID: UUID? = nil) {
        guard let batch = batchID.map({ id in undoBatches.first { $0.moves.first?.id == id } }) ?? lastUndo,
              let key = batch.moves.first?.id else { return }
        let requested = batch.moves.filter { fileID == nil || $0.id == fileID }
        guard !requested.isEmpty else { return }
        run(automationText("원래 위치로 복원 중", "Restoring original locations")) {
            await self.readApps()
            guard await self.refreshExclusions(automatic: false), !self.suspended,
                  !self.journalBlocked, self.beginMutation(),
                  let index = self.undoBatches.firstIndex(where: { $0.moves.first?.id == key }) else { return }
            self.preferences.autoSort = false
            var result = [MoveResult]()
            var left = batch.moves
            for move in requested {
                guard !self.suspended, await self.refreshExclusions(automatic: false), !self.suspended else { break }
                guard self.fileAllowed(move.destination), self.fileAllowed(move.source) else { continue }
                guard await self.checkpoint(self.undoBatches, undoing: move.id) else { return }
                if self.suspended { _ = await self.checkpoint(self.undoBatches); break }
                let outcome = await Task.detached(priority: .utility) {
                    Organizer().undo([move], root: batch.root)
                }.value
                result += outcome
                if outcome.first?.success == true { left.removeAll { $0.id == move.id } }
                var batches = self.undoBatches
                if left.isEmpty { batches.remove(at: index) }
                else { batches[index] = UndoBatch(root: batch.root, date: batch.date, moves: left) }
                guard await self.checkpoint(batches) else { return }
                self.undoBatches = batches
            }
            self.showResults(automationText("분류 취소", "Undo sorting"), success: result.filter(\.success).count,
                             total: requested.count, error: result.first(where: { !$0.success })?.message, automatic: false)
            await self.readFiles()
        }
    }

    private func showResults(_ title: String, success: Int, total: Int, error: String?, automatic: Bool) {
        let detail = automationText("\(success)개 완료 · \(total - success)개 건너뜀", "\(success) completed · \(total - success) skipped")
        if total > success {
            issue(title, detail + " · " + (error ?? automationText("사용 중일 수 있어 보호했습니다.", "Protected because it may be in use.")), automatic: automatic)
        } else {
            record(title, detail)
        }
    }

    func readInstallers(automatic: Bool = false) async {
        guard let root = preferences.downloads else { return }
        let days = preferences.installerDays
        do {
            let result = try await Task.detached(priority: .utility) {
                let service = StorageCleaner()
                var items = try service.installers(root: root, minimumDays: days)
                let folder = root.appendingPathComponent("설치 파일", isDirectory: true)
                if FileManager.default.fileExists(atPath: folder.path),
                   let sorted = try? service.installers(root: folder, minimumDays: days) {
                    items += sorted
                }
                return items
            }.value
            guard root == preferences.downloads, days == preferences.installerDays else { return }
            installers = result.filter { !exclusions.isIgnored(path: $0.url.path) }
            installersChecked = Date()
        } catch {
            installers = []
            installersChecked = nil
            issue(automationText("설치 파일 검사 실패", "Installer scan failed"), error.localizedDescription, automatic: automatic)
        }
    }

    func readCaches() async {
        let days = preferences.cacheDays
        do {
            let result = try await Task.detached(priority: .utility) {
                try StorageCleaner().caches(minimumDays: days)
            }.value
            guard days == preferences.cacheDays else { return }
            caches = result.filter { !exclusions.isIgnored(path: $0.url.path) }
            cacheChecked = Date()
        } catch {
            caches = []
            cacheChecked = nil
            issue(automationText("캐시 검사 실패", "Cache scan failed"), error.localizedDescription)
        }
    }

    func readRareApps() async {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let days = preferences.installerDays
        rareApps = await Task.detached(priority: .utility) { RareApp.candidates(running: running, days: days) }.value
        appsChecked = Date()
    }

    func trash(_ items: [StorageItem], cache: Bool) {
        guard !items.isEmpty else { return }
        run(automationText("휴지통으로 이동 중", "Moving to Trash")) {
            guard let log = self.deletionLog, self.beginMutation() else { return }
            let run = UUID()
            var done = Set<URL>()
            var failure: String?
            var warning = false
            for item in items {
                guard !self.suspended, await self.refreshExclusions(automatic: false), !self.suspended else { break }
                guard !self.exclusions.isIgnored(path: item.url.path) else { continue }
                let result = await AutomationTrash.move(item.url, cache: cache, run: run, log: log) {
                    guard let output = StorageCleaner().trash([item]).first, output.success else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    return output.destination
                }
                if result.moved { done.insert(item.url) }
                if result.warning { warning = true; break }
                if let detail = result.detail { failure = detail }
            }
            if !done.isEmpty { self.onTrashChanged() }
            let count = items.filter { done.contains($0.url) }.reduce(Int64(0)) { $0 + $1.bytes }
            self.showResults((cache ? automationText("캐시", "Cache") : automationText("설치 파일", "Installers")) + automationText(" 휴지통 이동 · ", " moved to Trash · ") + bytes(count),
                             success: done.count, total: items.count, error: failure, automatic: false)
            if warning { self.issue(automationText("기록 확인 필요", "Review history"), automationText("복원 정보를 확인할 수 없어 중지했습니다. Finder와 휴지통을 확인하세요.", "Stopped because recovery details could not be verified. Check Finder and Trash.")) }
            if cache { self.caches.removeAll { done.contains($0.url) } }
            else { self.installers.removeAll { done.contains($0.url) } }
        }
    }
}
