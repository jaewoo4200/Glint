// GlintCore model · SelfRemoval: removing Glint itself (설정 › 일반 › Glint 제거).
//
// The removal is plan → confirm sheet → execute, like every destructive path: `plan(options:)` lists only what exists
// (with its size), `execute(plan)` streams one result per step and ends with a report. The steps, in order:
//   1. unregister the privileged helper   2. delete the assistant's keychain items   3. withdraw delivered notices
//   4. (option, on by default) move Glint's own folders and preferences to the Trash   5. move the app bundle to the
//   Trash   6. quit, only when nothing failed.
// Paths come from a fixed allow list built from the bundle ID (`SelfRemovalPaths`); nothing else is ever accepted.
import Foundation

public struct SelfRemovalOptions: Sendable, Hashable {
    /// "설정과 기록도 지우기": Glint's folders, preferences and deletion history go to the Trash as well.
    public var removeSettingsAndHistory: Bool

    public init(removeSettingsAndHistory: Bool = true) {
        self.removeSettingsAndHistory = removeSettingsAndHistory
    }
}

/// One allow-listed location. The raw values never change: tests and logs name them.
public enum SelfRemovalItemKind: String, Sendable, Hashable, CaseIterable, Codable {
    case supportFolder
    case caches
    case httpStorage
    case savedState
    case preferences
    case appBundle

    /// The data kinds of step 4, in the order they are moved.
    public static let dataKinds: [SelfRemovalItemKind] = [.supportFolder, .caches, .httpStorage, .savedState, .preferences]
}

/// The fixed allow list: every path derives from the bundle ID, the home folder and the running bundle's URL.
public struct SelfRemovalPaths: Sendable, Hashable {
    public let bundleID: String
    public let homePath: String
    public let bundlePath: String

    public init(bundleID: String, homePath: String, bundlePath: String) {
        self.bundleID = bundleID
        self.homePath = Self.trimmed(homePath)
        self.bundlePath = Self.trimmed(bundlePath)
    }

    public func path(for kind: SelfRemovalItemKind) -> String {
        let library = homePath + "/Library/"
        return switch kind {
        case .supportFolder: library + "Application Support/" + bundleID
        case .caches: library + "Caches/" + bundleID
        case .httpStorage: library + "HTTPStorages/" + bundleID
        case .savedState: library + "Saved Application State/" + bundleID + ".savedState"
        case .preferences: library + "Preferences/" + bundleID + ".plist"
        case .appBundle: bundlePath
        }
    }

    /// The one kind whose allow-listed path is exactly `path`, nil for any other path.
    public func kind(of path: String) -> SelfRemovalItemKind? {
        SelfRemovalItemKind.allCases.first { self.path(for: $0) == Self.trimmed(path) }
    }

    /// Why the bundle at `bundlePath` is not moved, nil when it may be: a build product of Xcode or SwiftPM (the
    /// developer's own copy) and a translocated copy (a read-only mirror macOS runs from a quarantined download).
    public static let developmentMarker = "/Build/Products/"
    public static let translocationMarker = "/AppTranslocation/"

    public var bundleSkip: SelfRemovalSkip? {
        if bundlePath.contains(Self.developmentMarker) { return .developmentBuild }
        if bundlePath.contains(Self.translocationMarker) { return .translocated }
        if !bundlePath.hasSuffix(".app") { return .notAnAppBundle }
        return nil
    }

    static func trimmed(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

/// Something that exists and will be moved (or is kept, when the option is off).
public struct SelfRemovalItem: Sendable, Hashable, Identifiable {
    public var kind: SelfRemovalItemKind
    public var path: String
    public var bytes: ByteCount
    /// Taken at plan time; execute re-reads it right before the move and refuses a different item.
    public var fingerprint: Fingerprint
    /// The folder could not be measured (it cannot be opened): `bytes` is only its own entry, so the sheet says
    /// "크기를 알 수 없어요" instead of a number.
    public var sizeUnknown: Bool

    public var id: SelfRemovalItemKind { kind }

    public init(kind: SelfRemovalItemKind, path: String, bytes: ByteCount, fingerprint: Fingerprint, sizeUnknown: Bool = false) {
        self.kind = kind
        self.path = path
        self.bytes = bytes
        self.fingerprint = fingerprint
        self.sizeUnknown = sizeUnknown
    }
}

public enum SelfRemovalSkip: String, Sendable, Hashable, Codable {
    /// The bundle path has /Build/Products/: the developer's build stays.
    case developmentBuild
    /// macOS runs this copy from App Translocation; the real one is elsewhere.
    case translocated
    /// The bundle path does not end in .app (a command-line run).
    case notAnAppBundle
    /// The bundle's Info.plist names another identifier.
    case notGlint
    /// Nothing there at execute time (moved or deleted since the plan).
    case vanished
}

public enum SelfRemovalRefusal: String, Error, Sendable, Hashable, Codable {
    /// The path is not one of the allow-listed locations.
    case outsideAllowList
    /// The item, or a folder on its way, is a symbolic link.
    case symlink
    /// The item at the path is not the one the plan measured.
    case changed
    /// An iCloud placeholder: never downloaded, never moved.
    case dataless
    /// A test process: the path is outside the fixture.
    case outsideTestFixture
    /// The location, or a folder on its way, cannot be opened (EACCES and the like): it may be there, so it is reported
    /// and Glint does not quit. The errno goes to the unified log.
    case unreadable
}

public enum SelfRemovalFailure: Sendable, Hashable {
    case refused(SelfRemovalRefusal)
    /// The helper is still registered after the request (ServiceManagement's state).
    case helperStillRegistered
    /// ServiceManagement did not say the helper is gone (`.unavailable` after the request): it may still be registered.
    case helperUnconfirmed
    case keychain
    /// The Trash move failed; `detail` is the errno or Cocoa code text.
    case trash(String)
}

public struct SelfRemovalPlan: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var options: SelfRemovalOptions
    /// Registered or waiting for approval: step 1 runs.
    public var unregistersHelper: Bool
    /// Providers with a stored key (or whose state could not be read): step 2 deletes them.
    public var assistantKeys: [AssistantProvider]
    /// Step 4's items when the option is on; empty otherwise.
    public var dataItems: [SelfRemovalItem]
    /// The same locations when the option is off: they stay.
    public var keptItems: [SelfRemovalItem]
    /// Step 5's bundle, nil when it is skipped (`bundleSkip`) or refused (`refusals`).
    public var appBundle: SelfRemovalItem?
    public var bundleSkip: SelfRemovalSkip?
    /// Locations found but refused at plan time (a symlink, a placeholder); they are reported and left alone.
    public var refusals: [SelfRemovalItemKind: SelfRemovalRefusal]

    public init(id: UUID = UUID(), options: SelfRemovalOptions, unregistersHelper: Bool, assistantKeys: [AssistantProvider],
                dataItems: [SelfRemovalItem], keptItems: [SelfRemovalItem], appBundle: SelfRemovalItem?,
                bundleSkip: SelfRemovalSkip?, refusals: [SelfRemovalItemKind: SelfRemovalRefusal]) {
        self.id = id
        self.options = options
        self.unregistersHelper = unregistersHelper
        self.assistantKeys = assistantKeys
        self.dataItems = dataItems
        self.keptItems = keptItems
        self.appBundle = appBundle
        self.bundleSkip = bundleSkip
        self.refusals = refusals
    }

    /// Everything the plan moves to the Trash, in order.
    public var trashItems: [SelfRemovalItem] { dataItems + (appBundle.map { [$0] } ?? []) }
    public var trashBytes: ByteCount { trashItems.reduce(0) { $0 + $1.bytes } }
}

public enum SelfRemovalStep: String, Sendable, Hashable, CaseIterable, Codable {
    case helper, assistantKeys, notices, data, appBundle, quit
}

public struct SelfRemovalResult: Sendable, Hashable, Identifiable {
    public enum Subject: Sendable, Hashable {
        case helper
        case assistantKey(AssistantProvider)
        case notices
        case preferencesDomain
        case item(SelfRemovalItemKind)
    }

    public enum Outcome: Sendable, Hashable {
        case done(trashedPath: String?)
        case skipped(SelfRemovalSkip)
        case failed(SelfRemovalFailure)
    }

    public var subject: Subject
    /// The item's path for `.item`, empty otherwise.
    public var path: String
    public var outcome: Outcome

    public var id: Subject { subject }
    public var isFailure: Bool { if case .failed = outcome { true } else { false } }

    public init(subject: Subject, path: String = "", outcome: Outcome) {
        self.subject = subject
        self.path = path
        self.outcome = outcome
    }
}

public struct SelfRemovalReport: Sendable, Hashable {
    public var results: [SelfRemovalResult]
    /// True when nothing failed and the quit step ran (the real app is ending).
    public var quits: Bool

    public init(results: [SelfRemovalResult], quits: Bool) {
        self.results = results
        self.quits = quits
    }

    public var failures: [SelfRemovalResult] { results.filter(\.isFailure) }
    public var hasFailures: Bool { !failures.isEmpty }
}

public enum SelfRemovalEvent: Sendable, Hashable {
    case step(SelfRemovalStep)
    case result(SelfRemovalResult)
    case finished(SelfRemovalReport)
}

public protocol SelfRemoving: Sendable {
    /// What a removal would do now: only locations that exist, with their sizes. Changes nothing.
    func plan(options: SelfRemovalOptions) async -> SelfRemovalPlan
    /// Runs the plan's steps in order, re-checking every path against the allow list and the plan's fingerprint right
    /// before it moves. Ends with `.finished`; quits the app afterwards only when nothing failed.
    func execute(_ plan: SelfRemovalPlan) -> AsyncStream<SelfRemovalEvent>
}
