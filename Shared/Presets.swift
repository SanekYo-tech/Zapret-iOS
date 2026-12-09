import Foundation

/// A built-in strategy. Flowseal profiles keep their original name and file so
/// people can compare them with the Windows bundle; the iOS section holds
/// recipes written for `tpws`.
///
/// A strategy carries both what zapret/winws does and what `tpws` can do on a
/// stock iPhone. The difference is shown in the app: nothing is silently
/// dropped. `commandLine` is the general-list profile; `googleCommandLine` is
/// the YouTube/Google-list profile when it differs.
public nonisolated struct Preset: Identifiable, Equatable, Hashable, Sendable {
    public enum Family: String, CaseIterable, Sendable {
        case classic, alt, experimental, fakeTLS, simpleFake, ios

        public var title: String {
            switch self {
            case .classic: String(localized: "Classic", bundle: .main)
            case .alt: "ALT"
            case .experimental: String(localized: "Experimental", bundle: .main)
            case .fakeTLS: "Fake TLS"
            case .simpleFake: "Simple Fake"
            case .ios: String(localized: "For iOS", bundle: .main)
            }
        }

        public var badge: String {
            self == .ios ? String(localized: "iOS", bundle: .main) : "zapret"
        }
    }

    /// The techniques a person can recognise on a strategy card.
    public enum Technique: String, CaseIterable, Sendable {
        case split, disorder, oob, tlsRecord, hostTricks, padding, quicFake, discordVoice, gameFilter

        public var title: String {
            switch self {
            case .split: String(localized: "Split", bundle: .main)
            case .disorder: String(localized: "Disorder", bundle: .main)
            case .oob: String(localized: "OOB byte", bundle: .main)
            case .tlsRecord: String(localized: "TLS records", bundle: .main)
            case .hostTricks: String(localized: "Host tricks", bundle: .main)
            case .padding: String(localized: "Padding", bundle: .main)
            case .quicFake: String(localized: "QUIC fake", bundle: .main)
            case .discordVoice: String(localized: "Discord voice", bundle: .main)
            case .gameFilter: String(localized: "Game filter", bundle: .main)
            }
        }

        public var symbol: String {
            switch self {
            case .split: "scissors"
            case .disorder: "arrow.left.arrow.right"
            case .oob: "exclamationmark.bubble"
            case .tlsRecord: "square.split.1x2"
            case .hostTricks: "textformat"
            case .padding: "text.badge.plus"
            case .quicFake: "bolt.horizontal.circle"
            case .discordVoice: "waveform"
            case .gameFilter: "gamecontroller"
            }
        }
    }

    /// The UDP part of a profile. The tunnel merges this with the global
    /// QUIC/Discord/Game switches; a strategy can turn a fake off when it
    /// would do more harm than good.
    public struct UDPRecipe: Equatable, Hashable, Sendable {
        public var quicFake: Bool
        public var discordVoice: Bool
        public var gameFilter: Bool
        public var quicPadding: Bool

        public init(quicFake: Bool = true, discordVoice: Bool = true,
                    gameFilter: Bool = false, quicPadding: Bool = false) {
            self.quicFake = quicFake
            self.discordVoice = discordVoice
            self.gameFilter = gameFilter
            self.quicPadding = quicPadding
        }

        public static let standard = UDPRecipe()
        public static let tcpOnly = UDPRecipe(quicFake: false, discordVoice: false)
    }

    public let id: String
    public let name: String
    public let symbol: String
    public let blurb: String
    /// tpws flags for the general list.
    public let commandLine: String
    /// tpws flags for the Google/YouTube list; nil means the same as `commandLine`.
    public let googleCommandLine: String?
    /// The original `general*.bat` file, when the profile comes from Flowseal.
    public let originFile: String?
    /// A short, readable form of the original winws/lua desync.
    public let originalCommand: String?
    public let family: Family
    public let techniques: [Technique]
    /// What cannot be reproduced through a SOCKS5 proxy, in plain words.
    public let compatibility: String?
    public let udp: UDPRecipe

    public init(_ id: String, _ name: String, symbol: String, blurb: String,
                commandLine: String, googleCommandLine: String? = nil,
                originFile: String? = nil, originalCommand: String? = nil,
                family: Family = .ios, techniques: [Technique] = [],
                compatibility: String? = nil, udp: UDPRecipe = .standard) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.blurb = blurb
        self.commandLine = commandLine
        self.googleCommandLine = googleCommandLine
        self.originFile = originFile
        self.originalCommand = originalCommand
        self.family = family
        self.techniques = techniques
        self.compatibility = compatibility
        self.udp = udp
    }

    public var arguments: [String] { CommandLineWords.split(commandLine) }
    public var googleArguments: [String] {
        googleCommandLine.map(CommandLineWords.split) ?? arguments
    }
    public var hasGoogleVariant: Bool {
        googleCommandLine != nil && googleCommandLine != commandLine
    }
    public var isFlowseal: Bool { family != .ios }
    public var compatibilityText: String {
        compatibility ?? String(localized: "Available on iOS through tpws without changes.", bundle: .main)
    }

    public static let all: [Preset] = [
        // MARK: - Flowseal: classic

        Preset("general", "general", symbol: "shield.lefthalf.filled",
               blurb: String(localized: "The base Flowseal profile: split after the first byte, again inside the domain, and a TLS record split at the server name.", bundle: .main),
               commandLine: "--split-pos=1,midsld --tlsrec=sniext+1",
               originFile: "general.bat",
               originalCommand: "multisplit pos=1 seqovl=681 (TLS), multisplit pos=1 seqovl=568 (HTTP)",
               family: .classic, techniques: [.split, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "seqovl and raw TCP fields are not available through SOCKS5; the profile uses two splits and a TLS record split instead.", bundle: .main)),
        Preset("alt", "ALT", symbol: "arrow.left.arrow.right",
               blurb: String(localized: "Fake TLS and a split of the first byte, the second-level domain, and the middle of the server name.", bundle: .main),
               commandLine: "--disorder --tlsrec=sniext+1",
               originFile: "general (ALT).bat",
               originalCommand: "fake + fakedsplit pos=1,sld+1,midsld+1 seqovl=620",
               family: .alt, techniques: [.disorder, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "Fake packets with a timestamp and seqovl need raw packets; disorder and a TLS record split are the closest socket-only equivalents.", bundle: .main)),
        Preset("alt2", "ALT2", symbol: "scissors",
               blurb: String(localized: "A split after the second byte and a second split inside the domain.", bundle: .main),
               commandLine: "--split-pos=2,midsld --tlsrec=sniext+1",
               originFile: "general (ALT2).bat",
               originalCommand: "multisplit pos=2 seqovl=652",
               family: .alt, techniques: [.split, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "The original overlaps sequence numbers (seqovl); iOS sends two normal segments instead.", bundle: .main)),
        Preset("alt3", "ALT3", symbol: "tag",
               blurb: String(localized: "Replaces the host name with a fake one, then splits around the real server name.", bundle: .main),
               commandLine: "--split-pos=host+1,midsld --disorder",
               originFile: "general (ALT3).bat",
               originalCommand: "fake hostfakesplit host=ya.ru",
               family: .alt, techniques: [.split, .disorder, .hostTricks, .quicFake, .discordVoice],
               compatibility: String(localized: "A fake host name cannot be injected into someone else's TLS handshake without raw packets; splitting around the real host name remains.", bundle: .main)),
        Preset("alt4", "ALT4", symbol: "square.split.2x2",
               blurb: String(localized: "A split at the start and in the domain, followed by disorder and a TLS record split.", bundle: .main),
               commandLine: "--split-pos=1,midsld --disorder --tlsrec=sniext+1",
               originFile: "general (ALT4).bat",
               originalCommand: "fake zero4 + tls_google3, multisplit pos=1,sld,sld+3,endhost-1 seqovl=600",
               family: .alt, techniques: [.split, .disorder, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "Several fake ClientHellos and seqovl are replaced by one split, disorder, and a TLS record split.", bundle: .main)),
        Preset("alt5", "ALT5", symbol: "burst.fill",
               blurb: String(localized: "syndata plus a multisplit in the domain; on iOS it becomes a wide split with a TLS record.", bundle: .main),
               commandLine: "--split-pos=1,midsld --tlsrec=sniext+1",
               originFile: "general (ALT5).bat",
               originalCommand: "syndata + multidisorder pos=1,midsld",
               family: .alt, techniques: [.split, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "syndata sends data in the SYN, which a SOCKS proxy cannot do; the split still keeps the name out of the first segment.", bundle: .main)),
        Preset("alt6", "ALT6", symbol: "scissors.badge.ellipsis",
               blurb: String(localized: "A minimal split after the first byte and a TLS record split at the server name.", bundle: .main),
               commandLine: "--split-pos=1 --tlsrec=sniext+1",
               originFile: "general (ALT6).bat",
               originalCommand: "multisplit pos=1 seqovl=681",
               family: .alt, techniques: [.split, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "seqovl is unavailable; the first-byte split and the TLS record split carry the profile.", bundle: .main)),
        Preset("alt7", "ALT7", symbol: "square.split.2x2",
               blurb: String(localized: "Four split points across the domain and the end of the host name.", bundle: .main),
               commandLine: "--split-pos=2,midsld,endhost-1 --tlsrec=sniext+1",
               originFile: "general (ALT7).bat",
               originalCommand: "multisplit pos=2,sld+2,midsld+2,endhost-3 seqovl=600",
               family: .alt, techniques: [.split, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "The split positions are kept; seqovl is replaced by the TLS record split.", bundle: .main)),
        Preset("alt8", "ALT8", symbol: "arrow.triangle.2.circlepath",
               blurb: String(localized: "Fake TLS packets with a wrong sequence number; on iOS it is disorder plus a TLS record split.", bundle: .main),
               commandLine: "--disorder --tlsrec=sniext+1",
               originFile: "general (ALT8).bat",
               originalCommand: "fake fake_default_tls tcp_seq=2, tls_sferum",
               family: .alt, techniques: [.disorder, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "Wrong sequence numbers are a raw-packet trick; disorder makes the filter see the segments in the wrong order instead.", bundle: .main)),
        Preset("alt9", "ALT9", symbol: "text.badge.xmark",
               blurb: String(localized: "Cuts the host out of the ClientHello and sends the rest in disorder.", bundle: .main),
               commandLine: "--split-pos=host+1,midsld --disorder",
               originFile: "general (ALT9).bat",
               originalCommand: "hostfakesplit host=ozon.ru tcp_md5",
               family: .alt, techniques: [.split, .disorder, .hostTricks, .quicFake, .discordVoice],
               compatibility: String(localized: "TCP MD5 signatures are not available; the host is split into its own segment instead.", bundle: .main)),
        Preset("alt10", "ALT10", symbol: "1.circle",
               blurb: String(localized: "The smallest profile: only disorder, no split and no TLS record.", bundle: .main),
               commandLine: "--disorder",
               originFile: "general (ALT10).bat",
               originalCommand: "fake tls_google tcp_ts=-600000",
               family: .alt, techniques: [.disorder, .quicFake, .discordVoice],
               compatibility: String(localized: "Fake packets are replaced by disorder. Try it when every split breaks a site.", bundle: .main)),
        Preset("alt11", "ALT11", symbol: "exclamationmark.bubble",
               blurb: String(localized: "A split after the first byte, an out-of-band byte, and a TLS record split.", bundle: .main),
               commandLine: "--split-pos=1 --oob --tlsrec=sniext+1",
               originFile: "general (ALT11).bat",
               originalCommand: "fake stun2 + tls_sferum, multisplit pos=1 seqovl=661",
               family: .alt, techniques: [.split, .oob, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "The OOB byte is sent as a real urgent byte; the fake blobs and seqovl are not reproducible.", bundle: .main)),
        Preset("alt12", "ALT12", symbol: "music.note.tv",
               blurb: String(localized: "Host fake split for YouTube, OOB byte for the general list.", bundle: .main),
               commandLine: "--split-pos=sniext+1 --oob --tlsrec=midsld",
               googleCommandLine: "--split-pos=host+1,midsld --disorder",
               originFile: "general (ALT12).bat",
               originalCommand: "hostfakesplit www.google.com (YouTube), fake + multisplit seqovl=661",
               family: .alt, techniques: [.split, .oob, .disorder, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "hostfakesplit is mapped to a host-boundary split; fake packets and seqovl are replaced by OOB and disorder.", bundle: .main)),
        Preset("alt13", "ALT13", symbol: "music.note.list",
               blurb: String(localized: "Host-boundary split for YouTube, OOB byte and TLS record for the other sites.", bundle: .main),
               commandLine: "--split-pos=sniext+1 --oob --tlsrec=sniext+1",
               googleCommandLine: "--split-pos=host+1,midsld --disorder",
               originFile: "general (ALT13).bat",
               originalCommand: "hostfakesplit www.google.com (YouTube), hostfakesplit mail.ru + tls_sochi_park",
               family: .alt, techniques: [.split, .oob, .disorder, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "The fake host and TLS blob are not injected; the host boundary is split and an OOB byte is used.", bundle: .main)),
        Preset("alt14", "ALT14", symbol: "arrow.up.arrow.down",
               blurb: String(localized: "Fake TLS and multidisorder at the first byte and the middle of the domain.", bundle: .main),
               commandLine: "--disorder --split-pos=1,midsld",
               originFile: "general (ALT14).bat",
               originalCommand: "fake zero4 + fake_default_tls, multidisorder pos=1,midsld",
               family: .alt, techniques: [.disorder, .split, .quicFake, .discordVoice],
               compatibility: String(localized: "The two fake packets are replaced by disorder; the split positions stay.", bundle: .main)),

        // MARK: - Flowseal: experimental and fake TLS

        Preset("exp", "EXP", symbol: "flask",
               blurb: String(localized: "An experimental profile: disorder, a split in the domain, and a TLS record split.", bundle: .main),
               commandLine: "--disorder --split-pos=1,midsld --tlsrec=sniext+1",
               originFile: "general (EXP).bat",
               originalCommand: "fake tls_sferum, multisplit pos=1 seqovl=480",
               family: .experimental, techniques: [.disorder, .split, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "seqovl and the fake TLS blob are replaced by disorder and two split points.", bundle: .main)),
        Preset("fta", "FAKE TLS AUTO", symbol: "wand.and.stars",
               blurb: String(localized: "Fake TLS auto: disorder and two split points, the usual first choice for a stubborn site.", bundle: .main),
               commandLine: "--disorder --split-pos=1,midsld --tlsrec=sniext+1",
               originFile: "general (FAKE TLS AUTO).bat",
               originalCommand: "fake zero4 + fake_default_tls, multidisorder pos=1,midsld",
               family: .fakeTLS, techniques: [.disorder, .split, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "Fake TLS packets need raw packets; disorder plus two splits is the iOS equivalent.", bundle: .main)),
        Preset("fta-alt", "FAKE TLS AUTO ALT", symbol: "wand.and.stars.inverse",
               blurb: String(localized: "Disorder with a TLS record split in the middle of the server name.", bundle: .main),
               commandLine: "--disorder --tlsrec=midsld",
               originFile: "general (FAKE TLS AUTO ALT).bat",
               originalCommand: "fake_default_tls tls_mod=rnd,dupsid, fakedsplit pos=1,sld+2,midsld-1",
               family: .fakeTLS, techniques: [.disorder, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "The randomized fake ClientHello is replaced by disorder and a TLS record split.", bundle: .main)),
        Preset("fta-alt2", "FAKE TLS AUTO ALT2", symbol: "wand",
               blurb: String(localized: "A first-byte split and a TLS record split in the middle of the server name.", bundle: .main),
               commandLine: "--split-pos=1 --tlsrec=midsld",
               originFile: "general (FAKE TLS AUTO ALT2).bat",
               originalCommand: "fake_default_tls, multisplit pos=1 seqovl=681",
               family: .fakeTLS, techniques: [.split, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "seqovl is unavailable; the two split points stay.", bundle: .main)),
        Preset("fta-alt3", "FAKE TLS AUTO ALT3", symbol: "sparkles",
               blurb: String(localized: "OOB byte plus a TLS record split in the middle of the server name.", bundle: .main),
               commandLine: "--split-pos=sniext+1 --oob --tlsrec=midsld",
               originFile: "general (FAKE TLS AUTO ALT3).bat",
               originalCommand: "fake zero4 + fake_default_tls, multisplit pos=1,midsld-1,endhost-1 seqovl=717",
               family: .fakeTLS, techniques: [.split, .oob, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "The fake blobs and seqovl are replaced by an OOB byte and two split points.", bundle: .main)),
        Preset("fta-alt4", "FAKE TLS AUTO ALT4", symbol: "sparkle.magnifyingglass",
               blurb: String(localized: "Disorder and a split in the domain; a heavier variant for filters that reassemble quickly.", bundle: .main),
               commandLine: "--disorder --split-pos=1,midsld",
               originFile: "general (FAKE TLS AUTO ALT4).bat",
               originalCommand: "fake zero4 + fake_default_tls, multidisorder pos=1,midsld",
               family: .fakeTLS, techniques: [.disorder, .split, .quicFake, .discordVoice],
               compatibility: String(localized: "Fake TLS and raw sequence numbers are replaced by disorder.", bundle: .main)),
        Preset("simple-fake", "SIMPLE FAKE", symbol: "square.split.1x2",
               blurb: String(localized: "Only a TLS record split for the general list; YouTube gets a host-boundary split.", bundle: .main),
               commandLine: "--tlsrec=sniext+1",
               googleCommandLine: "--split-pos=host+1,midsld --disorder",
               originFile: "general (SIMPLE FAKE).bat",
               originalCommand: "fake tls_google (general), hostfakesplit www.google.com (YouTube)",
               family: .simpleFake, techniques: [.tlsRecord, .split, .disorder, .quicFake, .discordVoice],
               compatibility: String(localized: "The fake TLS packet is replaced by a TLS record split; YouTube uses the host split.", bundle: .main)),
        Preset("simple-fake-alt", "SIMPLE FAKE ALT", symbol: "square.split.1x2",
               blurb: String(localized: "One OOB byte at the server name; the smallest aggressive profile.", bundle: .main),
               commandLine: "--split-pos=sniext+1 --oob",
               originFile: "general (SIMPLE FAKE ALT).bat",
               originalCommand: "fake stun2 + tls_google tcp_seq=2",
               family: .simpleFake, techniques: [.oob, .split, .quicFake, .discordVoice],
               compatibility: String(localized: "The fake packets are replaced by an OOB byte at the server name.", bundle: .main)),
        Preset("simple-fake-alt2", "SIMPLE FAKE ALT2", symbol: "square.split.1x2",
               blurb: String(localized: "Disorder inside the server name with a TLS record split.", bundle: .main),
               commandLine: "--disorder --tlsrec=sniext+1",
               originFile: "general (SIMPLE FAKE ALT2).bat",
               originalCommand: "fake stun2 + tls_sferum tcp_ts=-600000",
               family: .simpleFake, techniques: [.disorder, .tlsRecord, .quicFake, .discordVoice],
               compatibility: String(localized: "The fake packets are replaced by disorder and a TLS record split.", bundle: .main)),

        // MARK: - iOS recipes

        Preset("mobile", String(localized: "Mobile (iOS)", bundle: .main), symbol: "antenna.radiowaves.left.and.right",
               blurb: String(localized: "For cellular networks and CGNAT: a first-byte split, disorder, a TLS record split, and host case changes.", bundle: .main),
               commandLine: "--split-pos=1 --disorder --tlsrec=sniext+1 --hostcase --domcase",
               family: .ios, techniques: [.split, .disorder, .tlsRecord, .hostTricks, .quicFake, .discordVoice],
               compatibility: String(localized: "Written for iOS. Try it when Flowseal profiles work on Wi-Fi but not on cellular.", bundle: .main)),
        Preset("tlsrec-split", String(localized: "TLS Record + Split", bundle: .main), symbol: "square.split.2x1",
               blurb: String(localized: "Cuts the TLS hello into two records, then splits the packet at the domain. Works on most providers.", bundle: .main),
               commandLine: "--tlsrec=sniext+1 --split-pos=1,midsld",
               family: .ios, techniques: [.tlsRecord, .split, .quicFake, .discordVoice]),
        Preset("split-domain", String(localized: "Split at Domain", bundle: .main), symbol: "scissors",
               blurb: String(localized: "Splits the first packet in the middle of the site name, so the filter never sees it whole.", bundle: .main),
               commandLine: "--split-pos=1,midsld",
               family: .ios, techniques: [.split, .quicFake, .discordVoice]),
        Preset("split-sni", String(localized: "Split at Server Name", bundle: .main), symbol: "tag",
               blurb: String(localized: "Splits the first packet right where the site name begins, before the filter can read it.", bundle: .main),
               commandLine: "--split-pos=sniext+1",
               family: .ios, techniques: [.split, .quicFake, .discordVoice]),
        Preset("multi-split", String(localized: "Split in Many Places", bundle: .main), symbol: "square.split.2x2",
               blurb: String(localized: "Cuts the first packet into several small pieces, so none of them shows the whole site name.", bundle: .main),
               commandLine: "--split-pos=1,sniext+1,host+1,midsld,endhost-1",
               family: .ios, techniques: [.split, .quicFake, .discordVoice]),
        Preset("split-disorder", String(localized: "Split + Disorder", bundle: .main), symbol: "arrow.left.arrow.right",
               blurb: String(localized: "Splits the packet and sends the pieces out of order.", bundle: .main),
               commandLine: "--split-pos=1,midsld --disorder",
               family: .ios, techniques: [.split, .disorder, .quicFake, .discordVoice]),
        Preset("oob", String(localized: "Out-of-Band Byte", bundle: .main), symbol: "exclamationmark.bubble",
               blurb: String(localized: "Adds an urgent byte between the pieces that the server drops but the filter reads.", bundle: .main),
               commandLine: "--split-pos=1 --oob",
               family: .ios, techniques: [.split, .oob, .quicFake, .discordVoice]),
        Preset("http-tricks", String(localized: "HTTP Header Tricks", bundle: .main), symbol: "textformat",
               blurb: String(localized: "Changes how the Host header is written, for sites that still use plain HTTP.", bundle: .main),
               commandLine: "--hostcase --hostdot --methodeol --split-pos=method+2",
               family: .ios, techniques: [.hostTricks, .split], udp: .tcpOnly),
        Preset("hostpad", String(localized: "Padded HTTP Header", bundle: .main), symbol: "text.badge.plus",
               blurb: String(localized: "Adds filler headers before the Host header, for plain HTTP sites where the filter reads only the start.", bundle: .main),
               commandLine: "--hostpad=1024",
               family: .ios, techniques: [.padding, .hostTricks], udp: .tcpOnly),
        Preset("everything", String(localized: "Everything at Once", bundle: .main), symbol: "bolt.shield",
               blurb: String(localized: "TLS records, split, disorder, and header tricks together. Try it when the others fail.", bundle: .main),
               commandLine: "--tlsrec=sniext+1 --split-pos=1,midsld --disorder --hostcase --domcase",
               family: .ios, techniques: [.tlsRecord, .split, .disorder, .hostTricks, .quicFake, .discordVoice],
               compatibility: String(localized: "A heavy profile; if a site breaks on it, use a simpler one.", bundle: .main)),
    ]

    public static let defaultID = "tlsrec-split"

    /// The profiles a quick Find a Strategy scan tries: the iOS recipes plus
    /// the Flowseal profiles that differ most from one another. The full list
    /// is still available in Strategies; a thorough scan builds its own matrix.
    public static let quickScan: [Preset] = {
        let ids = ["tlsrec-split", "general", "alt", "alt2", "alt4", "alt8", "alt12",
                   "fta", "fta-alt", "simple-fake", "simple-fake-alt2", "mobile",
                   "split-disorder", "oob", "everything"]
        return ids.compactMap(with)
    }()

    public static func with(id: String) -> Preset? { all.first { $0.id == id } }

    public static func first(in family: Family) -> Preset? { all.first { $0.family == family } }
}
