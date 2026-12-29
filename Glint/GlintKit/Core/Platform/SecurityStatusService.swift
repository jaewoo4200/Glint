import Foundation

/// Read-only, bounded commands. Unknown output or a failed command never counts as protection enabled.
public struct SecurityStatusService: SecurityChecking {
    public init() {}
    public func check() async -> [SecurityCheck] {
        await withTaskGroup(of: SecurityCheck.self) { group in
            for kind in SecurityCheck.Kind.allCases {
                group.addTask {
                    let command = Self.command(kind)
                    let result = await ProcessRunner.run(command.0, command.1,
                                                         environment: ["LC_ALL": "C", "LANG": "C"], timeout: .seconds(5))
                    return SecurityCheck(kind: kind,
                                         state: Self.parse(kind, output: result.stdoutText, succeeded: result.succeeded),
                                         checkedAt: Date())
                }
            }
            var results: [SecurityCheck] = []
            for await result in group { results.append(result) }
            return SecurityCheck.Kind.allCases.compactMap { kind in results.first { $0.kind == kind } }
        }
    }

    static func command(_ kind: SecurityCheck.Kind) -> (String, [String]) {
        switch kind {
        case .gatekeeper: ("/usr/sbin/spctl", ["--status"])
        case .sip: ("/usr/bin/csrutil", ["status"])
        case .fileVault: ("/usr/bin/fdesetup", ["status"])
        case .firewall: ("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        }
    }

    static func parse(_ kind: SecurityCheck.Kind, output: String, succeeded: Bool) -> SecurityCheck.State {
        guard succeeded else { return .unknown }
        let value = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch (kind, value) {
        case (.gatekeeper, "assessments enabled"), (.sip, "system integrity protection status: enabled."),
             (.fileVault, "filevault is on."), (.firewall, "firewall is enabled. (state = 1)"):
            return .enabled
        case (.gatekeeper, "assessments disabled"), (.sip, "system integrity protection status: disabled."),
             (.fileVault, "filevault is off."), (.firewall, "firewall is disabled. (state = 0)"):
            return .disabled
        default: return .unknown
        }
    }
}
