import Foundation
import Observation

// Read only published GitHub metadata. The button always opens this project's release page.
// No URL from the server, executable, token, cookies, file list or device identifier is used.
nonisolated struct GlintRelease: Comparable, Sendable {
    // release.sh stamps and verifies this value before signing. Unpackaged
    // developer/test executables have no distribution identity.
    static let current = GlintRelease(tag: Bundle.main.object(forInfoDictionaryKey: "GlintReleaseTag") as? String ?? "")
        ?? GlintRelease(tag: "v0.0.0-beta.1")!
    var preview = ""
    static func == (a: Self, b: Self) -> Bool { a.version == b.version && a.suffix == b.suffix }
    let major: Int
    let minor: Int
    let patch: Int
    private enum Stage: Int { case beta, rc, stable }
    private let stage: Stage
    private let number: Int
    var beta: Int? { stage == .beta ? number : nil }
    var isPrerelease: Bool { stage != .stable }

    init?(tag: String) {
        guard tag.utf8.count < 70,
              let match = tag.wholeMatch(of: /v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-(beta|rc)\.([1-9][0-9]*))?/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else { return nil }
        if let channel = match.4, let raw = match.5 {
            guard let value = Int(raw) else { return nil }
            stage = channel == "beta" ? .beta : .rc
            number = value
        } else {
            stage = .stable
            number = 0
        }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    var version: String { "\(major).\(minor).\(patch)" }
    var suffix: String {
        switch stage {
        case .beta: "-beta.\(number)"
        case .rc: "-rc.\(number)"
        case .stable: ""
        }
    }
    var label: String {
        switch stage {
        case .beta: "\(version) Beta \(number)"
        case .rc: "\(version) RC \(number)"
        case .stable: version
        }
    }
    var url: URL { URL(string: "https://github.com/jaewoo4200/Glint/releases/tag/v\(version)\(suffix)")! }

    static func < (a: Self, b: Self) -> Bool {
        if a.major != b.major { return a.major < b.major }
        if a.minor != b.minor { return a.minor < b.minor }
        if a.patch != b.patch { return a.patch < b.patch }
        if a.stage != b.stage { return a.stage.rawValue < b.stage.rawValue }
        return a.number < b.number
    }

    private struct Row: Decodable {
        let tag_name: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int
        }
    }

    enum ChannelError: Error { case noStableRelease }

    static func newest(in data: Data, includeBeta: Bool = current.isPrerelease) throws -> Self {
        let rows = try JSONDecoder().decode([Row].self, from: data)
        let versions = rows.compactMap { row -> Self? in
            guard !row.draft, var release = Self(tag: row.tag_name), release.isPrerelease == row.prerelease,
                  row.assets.contains(where: { $0.name == "Glint-\(release.version)\(release.suffix)-arm64.zip"
                      && $0.size > 0 && $0.state == "uploaded" }) else { return nil }
            // Plain text only. No links or rich content from the server.
            release.preview = String((row.body ?? "").split(whereSeparator: \.isNewline)
                .prefix(5).joined(separator: "\n").prefix(480))
            return release
        }
        guard !versions.isEmpty else { throw URLError(.cannotParseResponse) }
        guard let newest = versions.filter({ includeBeta || !$0.isPrerelease }).max() else {
            throw ChannelError.noStableRelease
        }
        return newest
    }

    static func fetch(includeBeta: Bool) async throws -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoReleaseRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let endpoint = URL(string: "https://api.github.com/repos/jaewoo4200/Glint/releases?per_page=100")!
        var request = URLRequest(url: endpoint)
        request.setValue("Glint-Update-Check", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_097_152 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try newest(in: data, includeBeta: includeBeta)
    }
}

nonisolated private final class NoReleaseRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@Observable final class ReleaseStore {
    enum State: Equatable { case idle, checking, current, noStableRelease, available(GlintRelease), failed }
    private let defaults: UserDefaults
    private let fetch: (@Sendable () async throws -> GlintRelease)?
    private let enabled: Bool
    private(set) var state: State = .idle
    private(set) var banner: GlintRelease?
    private(set) var checkedAt: Date?
    var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "updates.automatic")
            if !automatic { banner = nil }
        }
    }
    var includeBeta: Bool {
        didSet {
            generation &+= 1
            defaults.set(includeBeta, forKey: "updates.beta." + (!GlintRelease.current.isPrerelease ? "stable" : "preview"))
            for key in ["updates.found", "updates.attempt", "updates.checked", "updates.hidden"] {
                defaults.removeObject(forKey: key)
            }
            state = .idle
            banner = nil
            checkedAt = nil
        }
    }
    private var generation = 0
    var showGuide: Bool

    init(defaults: UserDefaults, enabled: Bool,
         fetch: (@Sendable () async throws -> GlintRelease)? = nil) {
        self.defaults = defaults
        self.enabled = enabled
        self.fetch = fetch
        let stable = !GlintRelease.current.isPrerelease
        let channel = defaults.object(forKey: "updates.beta." + (stable ? "stable" : "preview")) as? Bool ?? !stable
        includeBeta = channel
        automatic = defaults.bool(forKey: "updates.automatic")
        checkedAt = defaults.object(forKey: "updates.checked") as? Date
        showGuide = enabled && !defaults.bool(forKey: "welcome.seen")
        if let tag = defaults.string(forKey: "updates.found"), let found = GlintRelease(tag: tag),
           (channel || !found.isPrerelease), found > .current {
            state = .available(found)
            if automatic, defaults.string(forKey: "updates.hidden") != found.label { banner = found }
        }
    }

    func finishGuide() {
        defaults.set(true, forKey: "welcome.seen")
        showGuide = false
    }

    func dismiss() {
        if let banner { defaults.set(banner.label, forKey: "updates.hidden") }
        banner = nil
    }

    func check(manual: Bool = false, now: Date = .now) async {
        guard enabled, state != .checking else { return }
        if !manual {
            guard automatic, !showGuide else { return }
            if let last = defaults.object(forKey: "updates.attempt") as? Date,
               (0..<86400).contains(now.timeIntervalSince(last)) { return }
        }
        defaults.set(now, forKey: "updates.attempt")
        generation &+= 1
        let request = generation
        state = .checking
        do {
            let channel = includeBeta
            let found: GlintRelease
            if let fetch { found = try await fetch() }
            else { found = try await GlintRelease.fetch(includeBeta: channel) }
            guard request == generation else { return }
            guard channel || !found.isPrerelease else { throw URLError(.cannotParseResponse) }
            checkedAt = now
            defaults.set(now, forKey: "updates.checked")
            defaults.set("v" + found.version + found.suffix, forKey: "updates.found")
            state = found > .current ? .available(found) : .current
            banner = found > .current && automatic && defaults.string(forKey: "updates.hidden") != found.label ? found : nil
        } catch GlintRelease.ChannelError.noStableRelease {
            guard request == generation else { return }
            state = .noStableRelease
            banner = nil
            checkedAt = now
            defaults.set(now, forKey: "updates.checked")
            defaults.removeObject(forKey: "updates.found")
        } catch {
            if request == generation { state = .failed }
        }
    }
}
