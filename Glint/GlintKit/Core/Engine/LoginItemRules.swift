// GlintCore engine · LoginItemRules: the deny list for login and background items, and the owner-app match.
//
// Data, not a hidden database (SYNTHESIS §7): an item whose label, program path or associated bundle id matches a
// rule is shown with its protection and never gets an action. Apple's own agents, endpoint security, VPN clients
// and device-management agents are the four groups a user must never switch off by accident from a cleaning tool.
import Foundation

public enum LoginItemRules {
    /// Reverse-DNS prefixes (matched at a dot boundary, case-insensitive).
    public static let applePrefixes = ["com.apple"]
    public static let securityPrefixes = [
        "com.crowdstrike", "com.sentinelone", "com.microsoft.wdav", "com.microsoft.defender", "com.sophos",
        "com.malwarebytes", "com.bitdefender", "com.eset", "com.kaspersky", "com.trendmicro", "com.symantec",
        "com.norton", "com.mcafee", "com.jamf.protect", "com.cisco.amp", "com.cisco.secureendpoint", "com.carbonblack",
        "com.vmware.carbonblack", "com.objective-see", "at.obdev.littlesnitch", "com.okta", "com.duosecurity",
        "com.paloaltonetworks.cortex", "com.cylance", "com.sophos.endpoint", "com.avast", "com.avg", "com.webroot",
        "com.intego", "com.f-secure", "com.withsecure", "com.elastic.endpoint", "com.tanium", "com.rapid7",
        "com.huntress", "com.qualys", "com.cloudflare.warp", "com.zscaler.zep",
    ]
    public static let vpnPrefixes = [
        "com.paloaltonetworks", "com.cisco.anyconnect", "com.cisco.secureclient", "com.tailscale", "io.tailscale", "com.wireguard",
        "net.openvpn", "org.openvpn", "com.fortinet", "com.pulsesecure", "net.pulsesecure", "com.ivanti.secureaccess",
        "com.zscaler", "com.nordvpn", "com.expressvpn", "com.protonvpn", "ch.protonvpn", "com.privateinternetaccess",
        "com.f5", "com.checkpoint", "com.sonicwall", "com.citrix", "org.mozilla.vpn", "com.mullvad", "net.mullvad",
        "com.surfshark", "com.cloudflare.1dot1dot1dot1", "com.netskope", "com.twingate", "com.perimeter81",
        "com.aws.vpnclient", "com.amazon.aws.vpnclient", "com.tunnelbear", "com.windscribe", "com.cyberghost",
        "com.ipvanish", "com.hotspotshield", "com.vyprvpn", "com.goldenfrog",
    ]
    public static let mdmPrefixes = [
        "com.jamf", "com.jamfsoftware", "com.kandji", "com.mosyle", "com.addigy", "com.hexnode", "com.microsoft.intune",
        "com.microsoft.companyportal", "com.fleetdm", "io.fleetdm", "com.manageengine", "com.ivanti", "com.mobileiron",
        "com.google.endpointverification", "com.vmware.airwatch", "com.airwatch", "com.vmware.hub", "com.omnissa",
        "com.absolute", "com.meraki", "com.cisco.meraki", "com.filewave", "com.munki", "com.googlecode.munki",
        "com.simplemdm", "com.miradore", "com.scalefusion", "com.rippling", "com.zoho.assist", "com.nudge",
        "com.github.macadmins",
    ]
    /// Words that mark a VPN client whatever the vendor id (matched as whole dot / dash separated tokens).
    public static let vpnTokens: Set<String> = ["vpn", "wireguard", "openvpn", "anyconnect", "globalprotect",
                                                "secureclient", "zerotrust", "ztna", "tailscale", "zscaler"]
    /// Program paths that are Apple's whatever the label says.
    public static let appleProgramPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/"]

    /// The protection of one item, or nil when Glint may act on it.
    public static func protection(label: String, bundleIDs: [BundleID] = [], program: String? = nil,
                                  ownBundleID: BundleID = AppPaths.bundleID) -> LoginItemProtection? {
        let ids = ([label] + bundleIDs).map { $0.lowercased() }
        if ids.contains(where: { hasPrefix($0, ownBundleID.lowercased()) }) { return .ownApp }
        if ids.contains(where: { id in applePrefixes.contains { hasPrefix(id, $0) } }) { return .apple }
        if let program, appleProgramPrefixes.contains(where: { program.hasPrefix($0) }), !program.hasPrefix("/usr/bin/env") {
            // A plain shell / interpreter under /usr/bin is a vendor script, not an Apple agent.
            if !["/usr/bin/", "/usr/sbin/"].contains(where: { program.hasPrefix($0) }) { return .apple }
        }
        if ids.contains(where: { id in mdmPrefixes.contains { hasPrefix(id, $0) } }) { return .mdm }
        if ids.contains(where: { id in securityPrefixes.contains { hasPrefix(id, $0) } }) { return .security }
        if ids.contains(where: { id in vpnPrefixes.contains { hasPrefix(id, $0) } }) { return .vpn }
        if ids.contains(where: { id in tokens(of: id).contains { vpnTokens.contains($0) } }) { return .vpn }
        if let program, tokens(of: (program as NSString).lastPathComponent.lowercased()).contains(where: { vpnTokens.contains($0) }) {
            return .vpn
        }
        return nil
    }

    /// `id == prefix` or `id` starts with `prefix.` (dot boundary: com.apple matches com.apple.x, not com.applesauce).
    static func hasPrefix(_ id: String, _ prefix: String) -> Bool {
        id == prefix || id.hasPrefix(prefix + ".")
    }

    static func tokens(of id: String) -> [String] {
        id.split { $0 == "." || $0 == "-" || $0 == "_" || $0 == " " }.map { String($0).lowercased() }
    }

    // MARK: Owner app

    public struct AppRef: Sendable, Hashable {
        public var url: URL
        public var name: String
        public var bundleID: BundleID?

        public init(url: URL, name: String, bundleID: BundleID? = nil) {
            self.url = url
            self.name = name
            self.bundleID = bundleID
        }
    }

    /// The installed app a job belongs to: the program lives inside the bundle, an associated bundle id names it, or
    /// the label is the app's bundle id (or a dotted child of it). Longest bundle id wins, as in ResourceMatching.
    public static func owner(ofLabel label: String, program: String?, associated: [BundleID], among apps: [AppRef]) -> AppRef? {
        if let program {
            let normalized = EngineEnvironment.normalized(program)
            if let inside = apps.filter({ normalized.hasPrefix(EngineEnvironment.normalized($0.url.path(percentEncoded: false)) + "/") })
                .max(by: { $0.url.path(percentEncoded: false).count < $1.url.path(percentEncoded: false).count }) {
                return inside
            }
        }
        let wanted = Set(associated.map { $0.lowercased() })
        let lowered = label.lowercased()
        let byID = apps.filter { app in
            guard let id = app.bundleID?.lowercased() else { return false }
            return wanted.contains(id) || hasPrefix(lowered, id)
        }
        return byID.max { ($0.bundleID?.count ?? 0) < ($1.bundleID?.count ?? 0) }
    }
}
