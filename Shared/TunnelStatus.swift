import Foundation

/// The counters and state the tunnel extension sends back to the app.
///
/// New fields decode as defaults, so an app built against an older extension
/// (or reading an older saved reply) keeps working.
public nonisolated struct TunnelStatus: Codable, Equatable, Sendable {
    public var txPackets: UInt64
    public var txBytes: UInt64
    public var rxPackets: UInt64
    public var rxBytes: UInt64

    /// Whether hev is sending UDP through ZapretUDPRelay right now.
    public var udpRunning: Bool
    /// The configured UDP mode, including `.off`; nil if settings are unreadable.
    public var udpMode: UDPMode?
    /// Datagrams accepted from hev.
    public var udpPacketsIn: UInt64
    /// Datagrams sent back to hev.
    public var udpPacketsOut: UInt64

    private enum CodingKeys: String, CodingKey {
        case txPackets, txBytes, rxPackets, rxBytes
        case udpRunning, udpMode, udpPacketsIn, udpPacketsOut
    }

    public init(txPackets: UInt64 = 0, txBytes: UInt64 = 0,
                rxPackets: UInt64 = 0, rxBytes: UInt64 = 0,
                udpRunning: Bool = false, udpMode: UDPMode? = nil,
                udpPacketsIn: UInt64 = 0, udpPacketsOut: UInt64 = 0) {
        self.txPackets = txPackets
        self.txBytes = txBytes
        self.rxPackets = rxPackets
        self.rxBytes = rxBytes
        self.udpRunning = udpRunning
        self.udpMode = udpMode
        self.udpPacketsIn = udpPacketsIn
        self.udpPacketsOut = udpPacketsOut
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        txPackets = try c.decodeIfPresent(UInt64.self, forKey: .txPackets) ?? 0
        txBytes = try c.decodeIfPresent(UInt64.self, forKey: .txBytes) ?? 0
        rxPackets = try c.decodeIfPresent(UInt64.self, forKey: .rxPackets) ?? 0
        rxBytes = try c.decodeIfPresent(UInt64.self, forKey: .rxBytes) ?? 0
        udpRunning = try c.decodeIfPresent(Bool.self, forKey: .udpRunning) ?? false
        udpMode = try c.decodeIfPresent(UDPMode.self, forKey: .udpMode)
        udpPacketsIn = try c.decodeIfPresent(UInt64.self, forKey: .udpPacketsIn) ?? 0
        udpPacketsOut = try c.decodeIfPresent(UInt64.self, forKey: .udpPacketsOut) ?? 0
    }
}
