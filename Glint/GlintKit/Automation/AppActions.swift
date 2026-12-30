// Adapted from skjing123-sketch/Effi v0.1.1 · AppActions.swift (used with permission).
import AppKit
import GlintAutomationCore

extension AutomationModel {
    func readApps() async {
        let current = runningApps().compactMap(AppRecord.init)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var nextDocs = [DocumentSnapshot]()
        var status = [String: String]()
        var verified = Set<String>()
        let adapter = self.adapter

        for app in current where app.supported && preferences.connected.contains(app.bundle) {
            guard !suspended else { return }
            do {
                let result = try await Task.detached(priority: .utility) { () -> [DocumentSnapshot] in
                    switch adapter.permission(for: app.pid, ask: false) {
                    case .allowed: return try adapter.scan(appID: app.bundle, pid: app.pid)
                    case .notDetermined: throw ConnectionError.notRequested
                    case .denied: throw ConnectionError.denied
                    case .unavailable: throw ConnectionError.unavailable
                    }
                }.value
                guard app.isCurrent else { continue }
                verified.insert(app.id)
                status[app.bundle] = automationText("연결됨 · 문서 \(result.count)개", "Connected · \(result.count) documents")
                nextDocs += result
            } catch {
                status[app.bundle] = error.localizedDescription
                if connections[app.bundle] != error.localizedDescription {
                    record(automationText("\(app.name) 문서 확인 보류", "\(app.name) · Document check deferred"), error.localizedDescription, warning: true)
                }
            }
        }
        nextDocs = documentGuard.check(nextDocs)
        var observations = [Observation]()
        for app in current where app.isCurrent {
            let children = nextDocs.filter { $0.pid == app.pid }
            var signatures = [String]()
            for doc in children {
                let state = "\(doc.modified):\(doc.fileModificationDate?.timeIntervalSince1970 ?? 0)"
                signatures.append(doc.id + state)
                observations.append(Observation(doc.id, state: state, active: app.active))
            }
            let scope = verified.contains(app.id) ? "verified" : "unknown"
            observations.append(Observation(app.id, state: scope + signatures.sorted().joined(separator: "|"),
                                            active: app.active))
        }
        tracker.observe(observations, now: now)
        lastAttempt = lastAttempt.filter { tracker[$0.key] != nil && now - $0.value < 3600 }
        monitored = verified
        connections = status
        docs = nextDocs
        apps = current.filter(\.isCurrent)
        checkedAt = Date()
    }

    func connect(_ app: AppRecord) {
        guard app.supported, app.isCurrent else { return }
        run(automationText("자동화 권한 확인 중", "Checking automation permission")) {
            let adapter = self.adapter
            let permission = await Task.detached {
                adapter.permission(for: app.pid, ask: true)
            }.value
            switch permission {
            case .allowed:
                self.preferences.connected.insert(app.bundle)
                self.record(automationText("\(app.name) 연결", "Connect \(app.name)"), automationText("열린 문서 상태를 확인합니다.", "Check open documents."))
            case .denied: self.issue(automationText("자동화 권한 필요", "Automation permission needed"), ConnectionError.denied.localizedDescription)
            case .notDetermined, .unavailable: self.issue(automationText("연결 보류", "Connection deferred"), ConnectionError.unavailable.localizedDescription)
            }
            await self.readApps()
        }
    }

    func disconnect(_ id: String) {
        preferences.allowControl(false, for: id)
        preferences.connected.remove(id)
        preferences.quitAllowed.remove(id)
        docs.removeAll { $0.appID == id }
        refresh()
    }

    func canQuit(_ app: AppRecord) -> Bool {
        guard !exclusions.isIgnored(bundleID: app.bundle), app.isCurrent, !app.active, !docs.contains(where: { $0.pid == app.pid }) else { return false }
        return !app.supported || (monitored.contains(app.id) && preferences.allowsControl(app.bundle))
    }

    func performRules() async {
        guard preferences.autoSave || preferences.autoClose else { return }
        let current = docs
        var changed = false
        for doc in current {
            guard !suspended, !preferences.paused else { break }
            guard let app = apps.first(where: { $0.pid == doc.pid }), app.isCurrent,
                  let action = policy.document(activity: tracker[doc.id], now: now, active: app.active,
                                               modified: doc.modified, canSave: doc.canSave, canClose: doc.canClose,
                                               optedIn: monitored.contains(app.id) && preferences.connected.contains(app.bundle)),
                  now - (lastAttempt[doc.id] ?? -3600) >= 900 else { continue }
            await documentAction(doc, save: action == .save, automatic: true)
            changed = true
        }
        // Keep the pre-action document list until the next pass so that closing
        // the last document never triggers an immediate application quit.
        for app in apps {
            guard !suspended, !preferences.paused else { break }
            guard app.canAutomateQuit, canQuit(app),
                  policy.application(activity: tracker[app.id], now: now, active: app.active,
                                     optedIn: preferences.quitAllowed.contains(app.bundle),
                                     verifiedEmpty: app.utility || monitored.contains(app.id)) == .quit,
                  lastAttempt[app.id] == nil else { continue }
            await quit(app, automatic: true)
        }
        if changed { await readApps() }
    }

    func requestDocument(_ doc: DocumentSnapshot, save: Bool) {
        run(save ? automationText("저장 중", "Saving") : automationText("문서 닫는 중", "Closing document")) {
            await self.documentAction(doc, save: save, automatic: false)
            await self.readApps()
        }
    }

    private func documentAction(_ doc: DocumentSnapshot, save: Bool, automatic: Bool) async {
        guard await refreshExclusions(automatic: automatic), !suspended,
              !exclusions.isIgnored(bundleID: doc.appID),
              let url = doc.url, !exclusions.isIgnored(path: url.path),
              !automatic || (!preferences.paused && (save ? preferences.autoSave : preferences.autoClose)),
              let app = apps.first(where: { $0.pid == doc.pid && $0.bundle == doc.appID }),
              preferences.allowsControl(doc.appID), monitored.contains(app.id),
              app.isCurrent, !app.active, save ? doc.canSave : (doc.canClose && !doc.modified) else {
            if !automatic { issue(automationText("작업 보류", "Action deferred"), automationText("사용 중이거나 문서 상태가 변경되었습니다. 새로고침 후 확인하세요.", "The document is in use or has changed. Refresh to check it again.")) }
            return
        }
        guard beginMutation() else { return }
        defer { onBusy(false) }
        let adapter = self.adapter
        lastAttempt[doc.id] = now
        let title = save ? automationText("문서 저장", "Save document") : automationText("문서 닫기", "Close document")
        do {
            let operation = Task.detached(priority: .utility) {
                guard !Task.isCancelled, !app.app.isActive, !app.app.isTerminated else { throw ConnectionError.busy }
                if save { try adapter.save(doc) } else { try adapter.close(doc) }
            }
            try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: { operation.cancel() }
            record((automatic ? automationText("자동 ", "Automatic ") : "") + title, "\(app.name) · \(doc.name)")
        } catch {
            issue(title + automationText(" 보류", " deferred"), "\(doc.name) · \(error.localizedDescription)", automatic: automatic)
        }
        tracker.touch(doc.id, now: now)
        tracker.touch(app.id, now: now)
    }

    func requestQuit(_ app: AppRecord) {
        run(automationText("종료 요청 중", "Requesting quit")) {
            await self.quit(app, automatic: false)
            try? await Task.sleep(for: .milliseconds(400))
            await self.readApps()
        }
    }

    private func quit(_ app: AppRecord, automatic: Bool) async {
        guard await refreshExclusions(automatic: automatic), canQuit(app) else {
            if !automatic { issue(automationText("종료 보류", "Quit deferred"), automationText("실행 중인 앱과 문서 상태를 확인하세요.", "Check running apps and open documents.")) }
            return
        }
        guard beginMutation() else { return }
        defer { onBusy(false) }
        lastAttempt[app.id] = now
        if app.supported {
            let adapter = self.adapter
            let empty = await Task.detached(priority: .utility) {
                (try? adapter.scan(appID: app.bundle, pid: app.pid).isEmpty) == true
            }.value
            guard empty else {
                issue(automationText("종료 보류", "Quit deferred"), automationText("\(app.name) · 열린 문서가 있거나 확인할 수 없습니다.", "\(app.name) · Documents are open or could not be checked."), automatic: automatic)
                return
            }
        }
        guard canQuit(app), !suspended,
              !automatic || (preferences.autoClose && !preferences.paused &&
                             preferences.quitAllowed.contains(app.bundle) && idle(app.id)) else { return }
        if app.app.terminate() {
            record(automatic ? automationText("자동 종료 요청", "Automatic quit request") : automationText("종료 요청", "Quit request"), automationText("\(app.name) · 앱에서 추가 확인을 요청할 수 있습니다.", "\(app.name) · The app may ask for confirmation."))
        } else {
            issue(automationText("종료 요청 실패", "Quit request failed"), automationText("\(app.name)에서 직접 확인하세요.", "Check directly in \(app.name)."), automatic: automatic)
        }
        tracker.touch(app.id, now: now)
    }
}

private enum ConnectionError: LocalizedError {
    case notRequested, denied, unavailable, busy
    var errorDescription: String? {
        switch self {
        case .notRequested: automationText("다시 연결해 자동화 권한을 허용하세요.", "Reconnect to allow automation.")
        case .denied: automationText("시스템 설정 → 개인정보 보호 및 보안 → 자동화에서 Glint의 접근을 허용하세요.", "Allow Glint in System Settings → Privacy & Security → Automation.")
        case .unavailable: automationText("대상 앱을 열고 다시 시도하세요.", "Open the target app and try again.")
        case .busy: automationText("앱을 사용 중이거나 종료했습니다.", "The app is in use or has quit.")
        }
    }
}
