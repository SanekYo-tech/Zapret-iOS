import Foundation

/// Which sites tpws changes traffic for.
public enum Scope: String, CaseIterable, Sendable, Codable {
    case allSites, listOnly
}

/// How the device looks up site names while the bypass is on.
public enum DNSChoice: String, CaseIterable, Sendable, Codable, Identifiable {
    /// Encrypted DNS (DNS over HTTPS) at Cloudflare. Gets past DNS blocks, and its
    /// traffic is TCP, so it goes through the tunnel like everything else.
    case cloudflare
    /// Encrypted DNS at Google.
    case google
    /// Encrypted DNS at Quad9.
    case quad9
    /// Encrypted DNS at AdGuard.
    case adguard
    /// Plain DNS at Cloudflare, for networks where DoH is filtered.
    case cloudflarePlain
    /// The provider's DNS. The tunnel still passes it; no encryption.
    case system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cloudflare: "Cloudflare"
        case .google: "Google"
        case .quad9: "Quad9"
        case .adguard: "AdGuard"
        case .cloudflarePlain: String(localized: "1.1.1.1 (unencrypted)", bundle: .main)
        case .system: String(localized: "Provider DNS (unencrypted)", bundle: .main)
        }
    }

    public var detail: String {
        switch self {
        case .cloudflare: "DoH · cloudflare-dns.com"
        case .google: "DoH · dns.google"
        case .quad9: "DoH · dns.quad9.net"
        case .adguard: "DoH · dns.adguard-dns.com"
        case .cloudflarePlain: "UDP/TCP · 1.1.1.1"
        case .system: String(localized: "As configured by the network", bundle: .main)
        }
    }

    public var servers: [String] {
        switch self {
        case .cloudflare, .cloudflarePlain: ["1.1.1.1", "1.0.0.1", "2606:4700:4700::1111"]
        case .google: ["8.8.8.8", "8.8.4.4", "2001:4860:4860::8888"]
        case .quad9: ["9.9.9.9", "149.112.112.112", "2620:fe::fe"]
        case .adguard: ["94.140.14.14", "94.140.15.15", "2a10:50c0::ad1:ff"]
        case .system: []
        }
    }

    public var dohURL: URL? {
        switch self {
        case .cloudflare: URL(string: "https://cloudflare-dns.com/dns-query")
        case .google: URL(string: "https://dns.google/dns-query")
        case .quad9: URL(string: "https://dns.quad9.net/dns-query")
        case .adguard: URL(string: "https://dns.adguard-dns.com/dns-query")
        case .cloudflarePlain, .system: nil
        }
    }
}

/// The files and settings the app and the tunnel extension share through the App Group.
public nonisolated enum AppGroup {
    /// The app's bundle ID, also inside the tunnel and widget extensions
    /// (their IDs are the app's plus ".tunnel" or ".widgets").
    public static let appBundleID: String = {
        var id = Bundle.main.bundleIdentifier ?? "com.example.zapret"
        for suffix in [".tunnel", ".widgets"] where id.hasSuffix(suffix) { id.removeLast(suffix.count) }
        return id
    }()

    /// The App Group this copy was signed with. Sideloading tools (AltStore,
    /// Feather, Sideloadly) re-sign with their own bundle IDs and may rename the
    /// group, so it is read from the embedded provisioning profile; builds
    /// without one (the simulator) use "group." plus the bundle ID.
    public static let id: String = SigningInfo.appGroup ?? "group." + appBundleID

    /// The tunnel extension's bundle ID, read from the extension inside the app,
    /// since re-signing may change it.
    public static let tunnelBundleID: String = SigningInfo.tunnelBundleID ?? appBundleID + ".tunnel"

    public static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
            ?? FileManager.default.temporaryDirectory
    }

    public static var configURL: URL { container.appending(path: "tunnel-config.json") }
    public static var hostlistURL: URL { container.appending(path: "hostlist.txt") }
    public static var excludeURL: URL { container.appending(path: "exclude.txt") }
    public static var logURL: URL { container.appending(path: "tpws.log") }
    /// Lines the extension itself writes: start, stop, errors.
    public static var tunnelLogURL: URL { container.appending(path: "tunnel.log") }

    public static var defaults: UserDefaults { UserDefaults(suiteName: id) ?? .standard }
}

/// What the app hands the tunnel extension before it starts.
public struct TunnelConfig: Codable, Equatable, Sendable {
    public static let currentVersion = 2

    /// Bumped when the shape changes; the tunnel can explain what to do.
    public var version: Int = TunnelConfig.currentVersion
    /// tpws strategy flags for the general list, like ["--split-pos=1,midsld"].
    public var strategy: [String]
    /// tpws strategy flags for list-google. Nil means the same as `strategy`.
    public var googleStrategy: [String]?
    public var scope: Scope
    public var dns: DNSChoice
    /// Whether the include list has any entries (tpws refuses an empty hostlist file).
    public var hasHostlist: Bool
    public var hasExcludes: Bool
    /// Subscribed lists, IP ranges, and the automatic list (nil: none).
    public var lists: TunnelLists?
    /// UDP relay settings.
    public var udp: UDPConfig
    /// Log every connection (tpws debug level 1) or only errors (level 0).
    public var verbose: Bool
    /// Also listen on the iPhone's Wi-Fi address, so other devices can use the proxy.
    public var shareOnNetwork: Bool
    /// The Wi-Fi IPv4 address to share on. The extension fills it in when it starts.
    public var shareAddress: String?

    public init(strategy: [String], googleStrategy: [String]? = nil, scope: Scope, dns: DNSChoice,
                hasHostlist: Bool, hasExcludes: Bool,
                lists: TunnelLists? = nil, udp: UDPConfig = UDPConfig(),
                verbose: Bool = SharedPrefs.verboseLog, shareOnNetwork: Bool = SharedPrefs.shareOnNetwork,
                shareAddress: String? = nil) {
        self.strategy = strategy
        self.googleStrategy = googleStrategy
        self.scope = scope
        self.dns = dns
        self.hasHostlist = hasHostlist
        self.hasExcludes = hasExcludes
        self.lists = lists
        self.udp = udp
        self.verbose = verbose
        self.shareOnNetwork = shareOnNetwork
        self.shareAddress = shareAddress
    }

    // Older saved files lack the newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        strategy = try c.decode([String].self, forKey: .strategy)
        googleStrategy = try c.decodeIfPresent([String].self, forKey: .googleStrategy)
        scope = try c.decode(Scope.self, forKey: .scope)
        dns = try c.decode(DNSChoice.self, forKey: .dns)
        hasHostlist = try c.decode(Bool.self, forKey: .hasHostlist)
        hasExcludes = try c.decode(Bool.self, forKey: .hasExcludes)
        lists = try c.decodeIfPresent(TunnelLists.self, forKey: .lists)
        udp = try c.decodeIfPresent(UDPConfig.self, forKey: .udp) ?? UDPConfig()
        verbose = try c.decodeIfPresent(Bool.self, forKey: .verbose) ?? true
        shareOnNetwork = try c.decodeIfPresent(Bool.self, forKey: .shareOnNetwork) ?? false
        shareAddress = try c.decodeIfPresent(String.self, forKey: .shareAddress)
    }

    /// The TCP port tpws listens on inside the extension; hev-socks5-tunnel connects to it.
    public static let socksPort = 10808
    /// The SOCKS5 UDP ASSOCIATE port for ZapretUDPRelay.
    public static let udpPort = 10809

    /// The full tpws argument list, starting with the program name.
    public var tpwsArguments: [String] {
        var out = ["tpws", "--socks", "--bind-addr=127.0.0.1"]
        // Every --bind-addr starts its own listener on the one --port.
        if shareOnNetwork, let shareAddress, NetworkShare.isShareable(shareAddress) {
            out.append("--bind-addr=\(shareAddress)")
        }
        out += ["--port=\(Self.socksPort)", "--debug=@\(AppGroup.logURL.path)"]
        // Level 1 logs every connection; level 0 only errors.
        if !verbose { out.append("--debug-level=0") }

        let extra = lists ?? TunnelLists()
        let path = { (name: String) in AppGroup.url(relative: name).path }

        // Both exclude lists go into every profile. If everything matches an
        // exclude, no profile matches and tpws passes the connection through.
        var excludes: [String] = []
        if hasExcludes { excludes.append("--hostlist-exclude=\(AppGroup.excludeURL.path)") }
        excludes += extra.hostlistExcludes.map { "--hostlist-exclude=\(path($0))" }
        excludes += extra.ipsetExcludes.map { "--ipset-exclude=\(path($0))" }

        // Ordered profiles: Google first, then the general list, then IPs.
        // tpws applies the first profile whose filters match.
        let generalProfiles = StrategyProfiles.split(strategy)
        let googleProfiles = googleStrategy.map(StrategyProfiles.split) ?? generalProfiles
        var profiles: [([String], [String])] = [] // (include filters, strategy flags)

        let googleIncludes = extra.googleHostlists.map { "--hostlist=\(path($0))" }
        if !googleIncludes.isEmpty {
            for profile in googleProfiles { profiles.append((googleIncludes, profile)) }
        }

        if scope == .allSites {
            // The general profile matches every site that is not excluded.
            for profile in generalProfiles { profiles.append(([], profile)) }
        } else {
            var generalIncludes: [String] = []
            if hasHostlist { generalIncludes.append("--hostlist=\(AppGroup.hostlistURL.path)") }
            generalIncludes += extra.hostlists.map { "--hostlist=\(path($0))" }
            if extra.autoHostlist { generalIncludes += TunnelLists.autoHostlistArguments }
            if !generalIncludes.isEmpty {
                for profile in generalProfiles { profiles.append((generalIncludes, profile)) }
            }
            let ipsetIncludes = extra.ipsets.map { "--ipset=\(path($0))" }
            if !ipsetIncludes.isEmpty {
                for profile in generalProfiles { profiles.append((ipsetIncludes, profile)) }
            }
            // My list with nothing in it: tpws only passes traffic through.
            if profiles.isEmpty { return out }
        }

        var first = true
        for (include, profile) in profiles {
            if !first { out.append("--new") }
            first = false
            out += include + excludes + profile
        }
        return out
    }

    public func save() throws {
        try JSONEncoder().encode(self).write(to: AppGroup.configURL, options: .atomic)
    }

    public static func load() throws -> TunnelConfig {
        try JSONDecoder().decode(TunnelConfig.self, from: Data(contentsOf: AppGroup.configURL))
    }
}
