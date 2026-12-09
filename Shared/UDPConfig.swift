import Foundation

/// How the tunnel treats UDP while the bypass is on.
///
/// `tpws` is a TCP SOCKS5 proxy, so UDP is handled by the small
/// `ZapretUDPRelay` bundled with the tunnel. This config is sent to it.
public enum UDPMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Pass UDP and add fake QUIC/Discord/Game packets before the real one.
    case fake
    /// Pass UDP untouched. Discord voice and QUIC keep working, but without
    /// desync.
    case direct
    /// Drop UDP/443 so apps fall back to TCP, where tpws is strongest. Other
    /// UDP (Discord voice, games) still passes.
    case blockQuic
    /// Do not run the relay. hev drops UDP.
    case off

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fake: String(localized: "Fake + pass through", bundle: .main)
        case .direct: String(localized: "Pass through", bundle: .main)
        case .blockQuic: String(localized: "Block QUIC", bundle: .main)
        case .off: String(localized: "Off", bundle: .main)
        }
    }

    public var detail: String {
        switch self {
        case .fake: String(localized: "QUIC, Discord voice, and games get fake packets first; real UDP still arrives.", bundle: .main)
        case .direct: String(localized: "UDP works normally. Useful when fakes break a game or a voice call.", bundle: .main)
        case .blockQuic: String(localized: "Apps fall back from QUIC to TCP, where tpws can split the handshake.", bundle: .main)
        case .off: String(localized: "No UDP at all. Name lookup switches to DoH; voice and games stop.", bundle: .main)
        }
    }

    /// Whether the relay should be started.
    public var runsRelay: Bool { self != .off }
    public var usesFakes: Bool { self == .fake }
}

/// UDP settings shared by the app and the tunnel.
public struct UDPConfig: Codable, Equatable, Sendable {
    public var mode: UDPMode = .fake
    /// TTL for fake datagrams. Small values keep fakes from reaching the
    /// server while the DPI still sees them.
    public var ttl = 8
    /// How many copies of a fake datagram to send.
    public var repeats = 6
    /// Send a fake QUIC Initial before real UDP/443 traffic.
    public var quicFake = true
    /// Send the Discord fake on its voice ports (19294-19344, 50000-50100).
    public var discordVoice = true
    /// Send the game fake for addresses in `gameIPSetFile`.
    public var gameFilter = false
    /// Add QUIC padding to real UDP/443 packets (Flowseal `udplen`).
    public var quicPadding = false
    public var padMin = 1200
    public var padMax = 1300
    /// Fake files, relative to the App Group container. The extension falls
    /// back to its bundled copies when a file is missing.
    public var quicFakeFile = "fakes/quic_initial_www_google_com.bin"
    public var discordFakeFile = "fakes/ACTIVE_DISCORD_UDP.bin"
    public var gameFakeFile = "fakes/ACTIVE_GAME_UDP.bin"
    /// Optional ipset for the game filter, relative to the App Group.
    public var gameIPSetFile: String?

    private enum CodingKeys: String, CodingKey {
        case mode, ttl, repeats, quicFake, discordVoice, gameFilter
        case quicPadding, padMin, padMax
        case quicFakeFile, discordFakeFile, gameFakeFile, gameIPSetFile
    }

    public init() {}

    // Older settings files predate some of these keys; each falls back to the
    // same value the property would have had.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(UDPMode.self, forKey: .mode) ?? .fake
        ttl = try c.decodeIfPresent(Int.self, forKey: .ttl) ?? 8
        repeats = try c.decodeIfPresent(Int.self, forKey: .repeats) ?? 6
        quicFake = try c.decodeIfPresent(Bool.self, forKey: .quicFake) ?? true
        discordVoice = try c.decodeIfPresent(Bool.self, forKey: .discordVoice) ?? true
        gameFilter = try c.decodeIfPresent(Bool.self, forKey: .gameFilter) ?? false
        quicPadding = try c.decodeIfPresent(Bool.self, forKey: .quicPadding) ?? false
        padMin = try c.decodeIfPresent(Int.self, forKey: .padMin) ?? 1200
        padMax = try c.decodeIfPresent(Int.self, forKey: .padMax) ?? 1300
        quicFakeFile = try c.decodeIfPresent(String.self, forKey: .quicFakeFile)
            ?? "fakes/quic_initial_www_google_com.bin"
        discordFakeFile = try c.decodeIfPresent(String.self, forKey: .discordFakeFile)
            ?? "fakes/ACTIVE_DISCORD_UDP.bin"
        gameFakeFile = try c.decodeIfPresent(String.self, forKey: .gameFakeFile)
            ?? "fakes/ACTIVE_GAME_UDP.bin"
        gameIPSetFile = try c.decodeIfPresent(String.self, forKey: .gameIPSetFile)
    }

    public var isEnabled: Bool { mode.runsRelay }
    public var clampedTTL: Int { min(max(ttl, 1), 255) }
    public var clampedRepeats: Int { min(max(repeats, 1), 20) }
    public var clampedPadMin: Int { min(max(padMin, 64), 1500) }
    public var clampedPadMax: Int { max(clampedPadMin, min(padMax, 1500)) }
}
