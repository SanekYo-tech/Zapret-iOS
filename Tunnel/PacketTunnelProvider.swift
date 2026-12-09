import Darwin
import Foundation
import NetworkExtension

/// The bypass: every app's TCP traffic arrives here as IP packets on the
/// tunnel. hev-socks5-tunnel turns them back into connections and hands them to
/// tpws (SOCKS5 on 127.0.0.1), which reshapes the first packets and connects to
/// the real site. The extension's own sockets skip the tunnel, so nothing loops.
///
/// UDP goes to ZapretUDPRelay instead: hev does UDP ASSOCIATE on its own port,
/// and the relay applies the fake QUIC/Discord/game packets, padding, or the
/// block-QUIC policy before forwarding the real datagram.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    nonisolated(unsafe) private static var exitWorkItem: DispatchWorkItem?
    private static let exitLock = NSLock()

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        Self.cancelPendingExit()
        nonisolated(unsafe) let done = completionHandler
        nonisolated(unsafe) let provider = self
        Task {
            do {
                try await provider.start()
                done(nil)
            } catch {
                done(error)
            }
        }
    }

    private func start() async throws {
        TunnelLog.reset()
        var config: TunnelConfig
        do { config = try TunnelConfig.load() } catch {
            TunnelLog.write("Could not read the settings: \(error.localizedDescription)")
            throw TunnelError.noConfig
        }
        if config.version < TunnelConfig.currentVersion {
            TunnelLog.write("Settings version \(config.version) is older than \(TunnelConfig.currentVersion); continuing.")
        }
        // Sharing: the Wi-Fi address other devices can reach, if there is one.
        config.shareAddress = nil
        if config.shareOnNetwork {
            config.shareAddress = NetworkShare.choose(from: NetworkShare.currentAddresses(), preferred: "en0")?.ip
            TunnelLog.write(config.shareAddress.map { "Sharing on \($0):\(TunnelConfig.socksPort)." }
                ?? "Sharing is on, but there is no Wi-Fi address.")
        }
        // tpws logs to a fresh file each start.
        try? Data().write(to: AppGroup.logURL)
        TunnelLog.write("Starting tpws: \(config.tpwsArguments.dropFirst().joined(separator: " "))")
        Engines.startTPWS(config.tpwsArguments)
        guard await Engines.waitForTPWS() else {
            TunnelLog.write("tpws did not start listening on port \(TunnelConfig.socksPort).")
            throw TunnelError.tpwsFailed
        }

        // The UDP relay must be listening before hev starts, so hev's first
        // UDP ASSOCIATE always has somewhere to go. Failing it is not fatal:
        // TCP still works, and hev then gets a config without a UDP port.
        let paths = Self.relayPaths(for: config.udp)
        var udpRunning = false
        if !config.udp.isEnabled {
            // A previous failed stop must not leave a relay on 10809.
            zudp_stop()
        }
        if config.udp.isEnabled {
            let mode = Self.zudpMode(config.udp.mode)
            let started = paths.quic.withCStringOrNil { quic in
                paths.discord.withCStringOrNil { discord in
                    paths.game.withCStringOrNil { game in
                        paths.ipset.withCStringOrNil { ipset in
                            paths.log.withCStringOrNil { log in
                                zudp_start(
                                    Int32(TunnelConfig.udpPort), mode,
                                    Int32(config.udp.clampedTTL), Int32(config.udp.clampedRepeats),
                                    config.udp.quicFake ? 1 : 0,
                                    config.udp.quicPadding ? 1 : 0,
                                    Int32(config.udp.clampedPadMin), Int32(config.udp.clampedPadMax),
                                    config.udp.discordVoice ? 1 : 0,
                                    config.udp.gameFilter ? 1 : 0,
                                    quic, discord, game, ipset, log) == 0
                            }
                        }
                    }
                }
            }
            udpRunning = started && zudp_is_running() != 0
            TunnelLog.write("UDP relay: mode \(config.udp.mode.rawValue), \(udpRunning ? "started" : "did not start").")
            if !udpRunning { zudp_stop() }
        } else {
            TunnelLog.write("UDP relay: off.")
        }

        var hevStarted = false
        do {
            try await setTunnelNetworkSettings(Self.networkSettings(dns: config.dns, udpEnabled: config.udp.isEnabled))

            let fd = zapret_tun_fd()
            guard fd >= 0 else {
                TunnelLog.write("Could not find the tunnel's file descriptor.")
                throw TunnelError.noTunnel
            }
            // Mark it before the call: startHev can throw only after its
            // thread has started, so the catch below must ask it to stop.
            hevStarted = true
            try Engines.startHev(tunFD: fd, udp: udpRunning)
            TunnelLog.write("Tunnel up.")
        } catch {
            // A failed start must not leave a relay thread or hev task behind.
            if hevStarted { hev_socks5_tunnel_quit() }
            zudp_stop()
            try? await setTunnelNetworkSettings(nil)
            throw error
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        TunnelLog.write("Stopping (reason \(reason.rawValue)).")
        // Joining the relay thread here is quick (the poll is woken by a pipe)
        // and guarantees no UDP socket survives into the next start.
        zudp_stop()
        hev_socks5_tunnel_quit()
        completionHandler()
        // tpws cannot be stopped from inside; leaving the process ends it, so
        // the next start gets a fresh tpws. A same-process restart cancels this
        // work item before it fires.
        Self.scheduleExit()
    }

    private static func cancelPendingExit() {
        exitLock.lock()
        exitWorkItem?.cancel()
        exitWorkItem = nil
        exitLock.unlock()
    }

    private static func scheduleExit() {
        let item = DispatchWorkItem { exit(0) }
        exitLock.lock()
        exitWorkItem?.cancel()
        exitWorkItem = item
        exitLock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    /// The app asks for counters with a message; the reply is JSON.
    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        var txp = 0, txb = 0, rxp = 0, rxb = 0
        hev_socks5_tunnel_stats(&txp, &txb, &rxp, &rxb)
        let status = TunnelStatus(
            txPackets: UInt64(txp), txBytes: UInt64(txb),
            rxPackets: UInt64(rxp), rxBytes: UInt64(rxb),
            udpRunning: zudp_is_running() != 0,
            udpMode: (try? TunnelConfig.load())?.udp.mode,
            udpPacketsIn: zudp_packets_in(),
            udpPacketsOut: zudp_packets_out())
        completionHandler?(try? JSONEncoder().encode(status))
    }

    private static func networkSettings(dns: DNSChoice, udpEnabled: Bool) -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = 1500
        let v4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.0"])
        v4.includedRoutes = [NEIPv4Route.default()]
        // LAN, link-local, multicast, and loopback stay on the local network:
        // mDNS, AirPlay, printers, and local games must keep working.
        v4.excludedRoutes = [
            ("10.0.0.0", "255.0.0.0"),
            ("100.64.0.0", "255.192.0.0"),
            ("127.0.0.0", "255.0.0.0"),
            ("169.254.0.0", "255.255.0.0"),
            ("172.16.0.0", "255.240.0.0"),
            ("192.168.0.0", "255.255.0.0"),
            ("224.0.0.0", "240.0.0.0"),
            ("255.255.255.255", "255.255.255.255"),
        ].map { NEIPv4Route(destinationAddress: $0.0, subnetMask: $0.1) }
        settings.ipv4Settings = v4

        let v6 = NEIPv6Settings(addresses: ["fd66:7a70:7265::1"], networkPrefixLengths: [64])
        v6.includedRoutes = [NEIPv6Route.default()]
        v6.excludedRoutes = [
            NEIPv6Route(destinationAddress: "::1", networkPrefixLength: 128),
            NEIPv6Route(destinationAddress: "fe80::", networkPrefixLength: 10),
            NEIPv6Route(destinationAddress: "fc00::", networkPrefixLength: 7),
            NEIPv6Route(destinationAddress: "ff00::", networkPrefixLength: 8),
        ]
        settings.ipv6Settings = v6

        // Plain DNS is UDP. If the relay is off, the query cannot reach the
        // network; DoH over TCP keeps browsing alive.
        let effective: DNSChoice = (!udpEnabled && (dns == .system || dns == .cloudflarePlain)) ? .cloudflare : dns
        if effective != dns { TunnelLog.write("UDP is off; DNS switched to Cloudflare DoH.") }
        switch effective {
        case .cloudflare, .google, .quad9, .adguard:
            let doh = NEDNSOverHTTPSSettings(servers: effective.servers)
            doh.serverURL = effective.dohURL
            doh.matchDomains = [""]
            settings.dnsSettings = doh
        case .cloudflarePlain:
            let plain = NEDNSSettings(servers: effective.servers)
            plain.matchDomains = [""]
            settings.dnsSettings = plain
        case .system:
            // Leave dnsSettings nil: use the DNS the network handed us.
            break
        }
        return settings
    }

    /// Absolute paths for the relay, or nil when that file is unavailable.
    private static func relayPaths(for udp: UDPConfig)
        -> (quic: String?, discord: String?, game: String?, ipset: String?, log: String?) {
        (resolveResource(udp.quicFakeFile),
         resolveResource(udp.discordFakeFile),
         resolveResource(udp.gameFakeFile),
         resolveResource(udp.gameIPSetFile),
         AppGroup.tunnelLogURL.path)
    }

    /// Prefer the App Group copy so lists and fakes can be updated by the app;
    /// fall back to the read-only copies inside the extension bundle.
    private static func resolveResource(_ relative: String?) -> String? {
        guard let relative, !relative.isEmpty else { return nil }
        let shared = AppGroup.url(relative: relative)
        if FileManager.default.fileExists(atPath: shared.path) { return shared.path }

        let filename = URL(fileURLWithPath: relative).lastPathComponent
        let extensionName = URL(fileURLWithPath: filename).pathExtension
        var base = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let aliases = [
            "flowseal-general": "list-general",
            "flowseal-google": "list-google",
            "flowseal-exclude": "list-exclude",
            "flowseal-ipset": "ipset-all",
        ]
        base = aliases[base] ?? base
        for subdirectory in ["flowseal/fakes", "flowseal/lists"] {
            if let bundled = Bundle.main.url(forResource: base,
                                             withExtension: extensionName.isEmpty ? nil : extensionName,
                                             subdirectory: subdirectory) {
                return bundled.path
            }
        }
        TunnelLog.write("Missing \(relative); that file is disabled.")
        return nil
    }

    private static func zudpMode(_ mode: UDPMode) -> Int32 {
        switch mode {
        case .off: Int32(ZUDP_MODE_OFF)
        case .direct: Int32(ZUDP_MODE_DIRECT)
        case .fake: Int32(ZUDP_MODE_FAKE)
        case .blockQuic: Int32(ZUDP_MODE_BLOCK_QUIC)
        }
    }
}

private extension Optional where Wrapped == String {
    /// Calls `body` with a C string, or nil, without copying the path.
    func withCStringOrNil<T>(_ body: (UnsafePointer<CChar>?) -> T) -> T {
        guard let value = self else { return body(nil) }
        return value.withCString(body)
    }
}

enum TunnelError: LocalizedError {
    case noConfig, tpwsFailed, hevFailed, noTunnel

    var errorDescription: String? {
        switch self {
        case .noConfig: String(localized: "The tunnel has no settings. Open Zapret and turn it on again.")
        case .tpwsFailed: String(localized: "tpws did not start. See the log.")
        case .hevFailed: String(localized: "The packet tunnel did not start. See the log.")
        case .noTunnel: String(localized: "The tunnel could not be opened.")
        }
    }
}

/// tpws and hev-socks5-tunnel each run their own blocking loop on a thread.
enum Engines {
    nonisolated(unsafe) private static var tpwsStarted = false

    static func startTPWS(_ arguments: [String]) {
        guard !tpwsStarted else { return }
        tpwsStarted = true
        let thread = Thread {
            // tpws keeps pointers into argv, so the strings are never freed.
            var argv = arguments.map { strdup($0) }
            argv.append(nil)
            let code = tpws_main(Int32(arguments.count), &argv)
            tpwsStarted = false
            TunnelLog.write("tpws exited with code \(code).")
        }
        thread.stackSize = 1 << 20
        thread.name = "tpws"
        thread.start()
    }

    /// True once tpws answers a SOCKS5 greeting, within about eight seconds.
    /// A bare TCP connect is not enough: it can hit a squatter on the port.
    static func waitForTPWS() async -> Bool {
        for _ in 0..<80 {
            if socks5Ready(port: TunnelConfig.socksPort) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    static func startHev(tunFD: Int32, udp: Bool) throws {
        let logURL = AppGroup.url(relative: "hev.log")
        try? Data().write(to: logURL)
        let escapedLog = logURL.path.replacingOccurrences(of: "'", with: "''")

        var lines = [
            "tunnel:",
            "  mtu: 1500",
            "socks5:",
            "  port: \(TunnelConfig.socksPort)"
        ]
        if udp {
            lines.append("  udp-port: \(TunnelConfig.udpPort)")
        }
        lines.append("  address: 127.0.0.1")
        if udp {
            lines.append("  udp: 'udp'")
        }
        lines += [
            "misc:",
            "  task-stack-size: 24576",
            "  tcp-buffer-size: 32768",
            "  udp-recv-buffer-size: 65536",
            "  max-session-count: 128",
            "  log-level: warn",
            "  log-file: '\(escapedLog)'"
        ]
        let yaml = lines.joined(separator: "\n")

        let thread = Thread {
            let bytes = Array(yaml.utf8)
            let code = hev_socks5_tunnel_main_from_str(bytes, UInt32(bytes.count), tunFD)
            TunnelLog.write("hev-socks5-tunnel exited with code \(code).")
        }
        thread.stackSize = 1 << 20
        thread.name = "hev"
        thread.start()
        // hev init is synchronous at the start of the loop. If the thread has
        // already finished, the config, lwIP, or a log file failed; treating
        // that as "up" would black-hole every request. A short grace period is
        // enough because a healthy hev stays in its event loop.
        usleep(300_000)
        if thread.isFinished {
            throw TunnelError.hevFailed
        }
    }

    private static func socks5Ready(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard connected else { return false }

        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let greeting: [UInt8] = [5, 1, 0]
        let sent = greeting.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, 3) }
        guard sent == 3 else { return false }
        var reply = [UInt8](repeating: 0, count: 2)
        let got = reply.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, 2) }
        return got == 2 && reply[0] == 5 && reply[1] == 0
    }
}

/// A small log of what the extension did, which the app shows on the Log page.
enum TunnelLog {
    static func reset() { try? Data().write(to: AppGroup.tunnelLogURL) }

    static func write(_ line: String) {
        let stamp = Date.now.formatted(date: .omitted, time: .standard)
        guard let data = "[\(stamp)] \(line)\n".data(using: .utf8) else { return }
        // ZapretUDPRelay appends its own lines to the same file from another
        // thread. O_APPEND keeps both writers from overwriting each other;
        // FileHandle's seek-then-write does not.
        let fd = AppGroup.tunnelLogURL.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        }
        guard fd >= 0 else {
            // Never truncate an existing log when the append open failed.
            if let handle = try? FileHandle(forWritingTo: AppGroup.tunnelLogURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
            return
        }
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
        Darwin.close(fd)
    }
}
