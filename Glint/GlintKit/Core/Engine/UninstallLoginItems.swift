// GlintCore engine · UninstallLoginItems: the uninstall step that unregisters an app's classic "open at login"
// entries (SYNTHESIS f.3 removal order: after the app quit). Shared by the live Uninstaller and the fake one.
//
//   plan     uninstall mode only, for an app whose bundle is part of the selection: the session entries whose
//            resolved URL is the bundle or lies inside it (ClassicLoginItemTarget.points, component by component).
//   run      after the quit and the Trash steps, and only for an app this run did not skip AND whose bundle this run
//            moved to the Trash. ClassicLoginItemAccess.remove matches id and URL again on a fresh snapshot. Intent and
//            result records as the other steps write them (method `.tool(.unregisterClassicLoginItem)`, no bytes, no
//            Trash path). A failure is that entry's result and a report note, never an error that hides the rest.
// Putting the app back from the Trash does not register the entry again: there is no undo for this step.
import Foundation

public enum UninstallLoginItems {
    /// What the record's path line says after the entry's target (History shows it as the row's name).
    public static let recordSuffix = " (로그인할 때 여는 항목)"

    // MARK: Plan

    /// - Parameter disposedPaths: the normalized paths the plan really moves (the user's disposal items and the
    ///   privileged ones). An app whose bundle the plan refused gets no entries: the sheet must not promise an
    ///   unregistration that the run will not make.
    public static func planned(_ selections: [UninstallSelection], mode: UninstallMode, entries: [ClassicLoginItem]?,
                               disposedPaths: Set<String>) -> [UninstallLoginItem] {
        guard mode == .uninstall, let entries, !entries.isEmpty else { return [] }
        var out: [UninstallLoginItem] = []
        var seen = Set<UInt32>()
        for selection in selections {
            guard case .app(let app) = selection.subject else { continue }
            let bundleIsDisposed = selection.resources.contains {
                $0.kind == .bundle && disposedPaths.contains(EngineEnvironment.normalized($0.id))
            }
            guard bundleIsDisposed else { continue }
            for entry in entries where opens(entry, app) && seen.insert(entry.itemID).inserted {
                out.append(UninstallLoginItem(appID: app.id, item: entry))
            }
        }
        return out
    }

    static func opens(_ entry: ClassicLoginItem, _ app: InstalledApp) -> Bool {
        ClassicLoginItemTarget.points(entry, into: app.url) || ClassicLoginItemTarget.points(entry, into: app.resolvedURL)
    }

    // MARK: Run

    /// Whether the entry found under the planned id, as LaunchServices resolves it NOW, is still the app's entry.
    /// The run asks after the bundle went to the Trash, and an entry's URL is resolved anew at every snapshot: it then
    /// follows the bundle to its place in the Trash (which the Trash may have renamed), or resolves to nothing. So an
    /// exact match with the URL of the plan would almost never hold. Accepted: no URL, the planned URL, a place
    /// inside a bundle this run trashed, or a Trash location only when the route gave no destination. When the
    /// destination is known, another item in that Trash is not this app's entry.
    static func isStillTheAppsEntry(_ url: URL?, planned: ClassicLoginItem, trashedBundles: [URL]) -> Bool {
        guard let url else { return true }
        if url == planned.url { return true }
        let now = ClassicLoginItem(itemID: planned.itemID, name: planned.name, url: url)
        return trashedBundles.contains { ClassicLoginItemTarget.points(now, into: $0) }
            || (trashedBundles.isEmpty && ClassicLoginItemTarget.isInTrash(url))
    }

    /// The apps whose bundle this run moved to the Trash (the user's disposal or the privileged route), each with
    /// the places its bundle went as far as the route reported them (empty: trashed, place not given).
    public static func trashedBundles(_ plan: UninstallPlan, disposal: DisposalReport,
                                      privileged: [DisposalItemResult]) -> [String: [URL]] {
        var trashedAt: [String: [URL]] = [:]
        for result in disposal.results + privileged where result.outcome == .trashed {
            let place = result.trashedPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
            trashedAt[EngineEnvironment.normalized(result.path), default: []] += place.map { [$0] } ?? []
        }
        var out: [String: [URL]] = [:]
        for selection in plan.selections {
            guard case .app(let app) = selection.subject else { continue }
            for bundle in selection.resources where bundle.kind == .bundle {
                guard let places = trashedAt[EngineEnvironment.normalized(bundle.id)] else { continue }
                out[app.id, default: []] += places
            }
        }
        return out
    }

    /// One result per planned entry, in plan order.
    public static func unregister(_ plan: UninstallPlan, moved: [String: [URL]], skipped: Set<String>,
                                  classic: (any ClassicLoginItemAccess)?, log: any DeletionLogging,
                                  now: @Sendable () -> Date) async -> [UninstallLoginItemResult] {
        var results: [UninstallLoginItemResult] = []
        for planned in plan.loginItems {
            guard let trashedBundles = moved[planned.appID], !skipped.contains(planned.appID) else {
                results.append(UninstallLoginItemResult(planned: planned, outcome: .kept))
                continue
            }
            results.append(await unregister(planned, plan: plan, trashedBundles: trashedBundles, classic: classic, log: log, now: now))
        }
        return results
    }

    private static func unregister(_ planned: UninstallLoginItem, plan: UninstallPlan, trashedBundles: [URL],
                                   classic: (any ClassicLoginItemAccess)?, log: any DeletionLogging,
                                   now: @Sendable () -> Date) async -> UninstallLoginItemResult {
        do {
            try await log.append(record(planned, plan: plan, phase: .intent, ts: now()))
        } catch {
            HistoryWriteWarning.report()
            Log.dispose.error("login item \(planned.item.itemID, privacy: .private): intent not recorded, left registered")
            return UninstallLoginItemResult(planned: planned, outcome: .failed, error: error)
        }
        let result = attempt(planned, trashedBundles: trashedBundles, classic: classic)
        do {
            try await log.append(record(planned, plan: plan, phase: .result, ts: now(), result: result))
        } catch {
            HistoryWriteWarning.report()
            Log.dispose.error("login item \(planned.item.itemID, privacy: .private): result not recorded (\(String(describing: error), privacy: .private))")
        }
        return result
    }

    /// Unregisters the entry with the planned id when what it resolves to now is still the app's
    /// (`isStillTheAppsEntry`). An entry that is no longer listed, or that opens something else by now, is left alone
    /// and is `.kept`, not a failure: there is nothing of this app left to unregister.
    private static func attempt(_ planned: UninstallLoginItem, trashedBundles: [URL],
                                classic: (any ClassicLoginItemAccess)?) -> UninstallLoginItemResult {
        guard let classic else {
            let unavailable = GlintError.toolFailed(command: ToolRunner.classicListCommand, status: -1, stderr: "unavailable")
            return UninstallLoginItemResult(planned: planned, outcome: .failed, error: unavailable)
        }
        let removal = classic.remove(planned.item) { url in
            isStillTheAppsEntry(url, planned: planned.item, trashedBundles: trashedBundles)
        }
        switch removal {
        case .success:
            return UninstallLoginItemResult(planned: planned, outcome: .unregistered)
        case .failure(.notFound):
            Log.dispose.notice("login item \(planned.item.itemID, privacy: .private): no longer this app's entry, left alone")
            return UninstallLoginItemResult(planned: planned, outcome: .kept)
        case .failure(let error):
            return UninstallLoginItemResult(planned: planned, outcome: .failed, error: error)
        }
    }

    /// What an entry's outcome is in the deletion log.
    static func recordOutcome(_ outcome: UninstallLoginItemResult.Outcome) -> DisposalOutcome {
        switch outcome {
        case .unregistered: .removed
        case .kept: .skipped
        case .failed: .failed
        }
    }

    /// The deletion-log line of one entry: no file, no bytes, the typed command as its method.
    public static func record(_ planned: UninstallLoginItem, plan: UninstallPlan, phase: DeletionPhase, ts: Date,
                              result: UninstallLoginItemResult? = nil) -> DeletionRecord {
        let item = planned.item
        let target = item.url.flatMap(ClassicLoginItemTarget.standardizedPath) ?? item.name
        return DeletionRecord(ts: ts, runID: plan.runID, phase: phase, module: .applications,
                              origin: .application(bundleID: bundleID(of: planned.appID, in: plan), kind: .bundle),
                              path: target + recordSuffix, fingerprint: noFile, bytes: 0,
                              method: .tool(.unregisterClassicLoginItem(itemID: item.itemID, url: item.url)),
                              outcome: result.map { recordOutcome($0.outcome) },
                              error: result?.error.map { "\($0)" })
    }

    static let noFile = Fingerprint(fsid: 0, inode: 0, fileType: 0, allocatedBytes: 0, mtimeNanoseconds: 0, linkCount: 0,
                                    ownerUID: 0, flags: 0, birthtimeNanoseconds: 0)

    static func bundleID(of appID: String, in plan: UninstallPlan) -> BundleID? {
        for selection in plan.selections {
            if case .app(let app) = selection.subject, app.id == appID { return app.bundleID }
        }
        return nil
    }

    /// The classic list is there to ask but gave nothing (uninstall mode only): the plan cannot name the entries.
    public static func isUnknown(_ entries: [ClassicLoginItem]?, classic: (any ClassicLoginItemAccess)?, mode: UninstallMode) -> Bool {
        mode == .uninstall && classic != nil && entries == nil
    }

    /// The note when the list could not be read at plan time and an app of the plan really went to the Trash: its
    /// entry, if it has one, is still registered, so the user is sent to the Login Items settings.
    public static func unknownListNote(_ plan: UninstallPlan, moved: [String: [URL]]) -> String? {
        plan.loginItemsUnknown && !moved.isEmpty ? UninstallToken.openLoginItemsSettings : nil
    }

    /// The report note when an entry could not be unregistered (nil when none failed).
    public static func note(for results: [UninstallLoginItemResult]) -> String? {
        results.contains { $0.outcome == .failed } ? UninstallToken.loginItemNotUnregistered : nil
    }
}
