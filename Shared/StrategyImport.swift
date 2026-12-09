import Foundation

/// Translates a zapret/winws command line (or the newer Lua desync syntax)
/// into the part of it that tpws can run on iOS.
///
/// This is deliberately conservative: it only emits flags that
/// `StrategyCheck` accepts, and it returns a note for every technique it
/// cannot reproduce (fake packets, seqovl, syndata, raw IP fields). The UI
/// shows those notes before saving.
public struct StrategyImport: Equatable, Sendable {
    public struct Result: Equatable, Sendable {
        /// Valid tpws flags for the general list.
        public var arguments: [String]
        /// Lines for the person: what was kept and what was replaced.
        public var notes: [String]
        /// The original flags when the input already looked like tpws.
        public var original: [String]
        /// True when the input was already a tpws command line.
        public var isNative: Bool
    }

    /// Parses one command line. Empty or unrecognised input returns nil.
    public static func parse(_ text: String) -> Result? {
        let words = CommandLineWords.split(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !words.isEmpty else { return nil }

        // Already a tpws strategy: every word is a --flag and none of the
        // zapret-only names are present.
        if words.allSatisfy({ $0.hasPrefix("--") }),
           !words.contains(where: { $0.hasPrefix("--dpi-desync") || $0.hasPrefix("--lua-desync") || $0.hasPrefix("--wf-") }) {
            let issues = StrategyCheck.issues(words)
            guard issues.isEmpty else { return nil }
            return Result(arguments: words, notes: [String(localized: "Already a tpws command line; kept as written.", bundle: .main)],
                          original: words, isNative: true)
        }

        let looksLikeZapret = words.contains { word in
            let w = word.lowercased()
            return w == "winws" || w == "winws2" || w.hasPrefix("--dpi-desync")
                || w.hasPrefix("--lua-desync") || w.hasPrefix("--filter-tcp")
                || w.hasPrefix("--filter-udp") || w.hasPrefix("--wf-")
        }
        guard looksLikeZapret else { return nil }

        var args: [String] = []
        var notes: [String] = []
        var sawSplit = false
        var sawDisorder = false
        var sawOob = false
        var sawTLS = false

        func add(_ flag: String) {
            if !args.contains(flag) { args.append(flag) }
        }

        func addSplit(_ positions: String) {
            let valid = positions.split(separator: ",")
                .map(String.init)
                .filter { StrategyCheck.isSplitPosition($0) }
            guard !valid.isEmpty else { return }
            let joined = valid.prefix(StrategyCheck.maximumSplits).joined(separator: ",")
            add("--split-pos=\(joined)")
            sawSplit = true
        }

        func parsePositions(_ value: String?) {
            guard let value, !value.isEmpty else { return }
            addSplit(value)
        }

        // The winws options and the Lua desync calls carry the same ideas in
        // different spellings. Read both.
        for word in words {
            let lower = word.lowercased()
            if lower.hasPrefix("--dpi-desync=") {
                let value = String(word.dropFirst("--dpi-desync=".count))
                for modePart in value.split(separator: ",") {
                    let mode = String(modePart)
                    switch mode {
                    case "multisplit", "split", "fakedsplit", "hostfakesplit":
                        // The positions come in a separate flag or in :pos=.
                        notes.append(String(localized: "\(mode) is mapped to tpws splits.", bundle: .main))
                    case "multidisorder", "disorder":
                        add("--disorder")
                        sawDisorder = true
                    case "fake":
                        notes.append(String(localized: "Fake packets need raw sockets; tpws uses splits and disorder instead.", bundle: .main))
                    case "syndata":
                        notes.append(String(localized: "syndata sends data in the SYN and cannot run through SOCKS5.", bundle: .main))
                    case "tlsrec":
                        add("--tlsrec=sniext+1")
                        sawTLS = true
                    case "oob", "disoob":
                        add("--oob")
                        sawOob = true
                    default:
                        break
                    }
                }
            } else if lower.hasPrefix("--dpi-desync-split-pos=") {
                parsePositions(String(word.dropFirst("--dpi-desync-split-pos=".count)))
            } else if lower.hasPrefix("--dpi-desync-split-seqovl") || lower.hasPrefix("--dpi-desync-fooling")
                        || lower.hasPrefix("--dpi-desync-ttl") || lower.hasPrefix("--dpi-desync-repeats") {
                notes.append(String(localized: "Raw packet fields (seqovl, fooling, TTL, repeats) are not available through SOCKS5.", bundle: .main))
            } else if lower.hasPrefix("--lua-desync=") {
                readLua(String(word.dropFirst("--lua-desync=".count)), add: add, addSplit: addSplit,
                        sawDisorder: &sawDisorder, sawOob: &sawOob,
                        sawTLS: &sawTLS, notes: &notes)
            } else if lower.hasPrefix("--filter-tcp=") {
                let value = String(word.dropFirst("--filter-tcp=".count))
                if StrategyCheck.isPortList(value) { add("--filter-tcp=\(value)") }
                else { notes.append(String(localized: "The TCP port filter was not understood and was left out.", bundle: .main)) }
            } else if lower.hasPrefix("--filter-udp=") || lower.hasPrefix("--hostlist") || lower.hasPrefix("--ipset")
                        || lower.hasPrefix("--wf-") || lower.hasPrefix("--lua-init") || lower.hasPrefix("--template")
                        || lower.hasPrefix("--payload") || lower.hasPrefix("--import") || lower.hasPrefix("--name=")
                        || lower.hasPrefix("--out-range") || lower.hasPrefix("--blob=") {
                // UDP and hostlist routing are handled by the app, not by a
                // strategy's tpws flags.
                continue
            } else if lower.hasPrefix("--new") {
                notes.append(String(localized: "Multiple winws groups are merged into one tpws profile.", bundle: .main))
            }
        }

        // A fake-only profile still needs one usable technique.
        if !sawSplit && !sawDisorder && !sawOob && !sawTLS {
            add("--tlsrec=sniext+1")
            notes.append(String(localized: "Nothing could be translated directly; the profile starts with a TLS record split.", bundle: .main))
        }
        // A TLS profile with no explicit split still benefits from a split
        // inside the server name.
        if !sawSplit && (sawDisorder || sawOob) {
            addSplit("sniext+1")
        }
        if sawOob && sawDisorder {
            args.removeAll { $0 == "--oob" }
            notes.append(String(localized: "OOB byte and disorder cannot be used together on iOS; disorder was kept.", bundle: .main))
        }

        let cleaned = args.filter { StrategyCheck.isValid([$0]) }
        guard !cleaned.isEmpty, StrategyCheck.isValid(cleaned) else { return nil }
        return Result(arguments: cleaned, notes: unique(notes), original: words, isNative: false)
    }

    private static func readLua(_ value: String, add: (String) -> Void,
                                addSplit: (String) -> Void,
                                sawDisorder: inout Bool, sawOob: inout Bool, sawTLS: inout Bool,
                                notes: inout [String]) {
        let name = value.split(separator: ":", maxSplits: 1).first.map(String.init) ?? value
        var fields: [String: String] = [:]
        for part in value.split(separator: ":") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { fields[pair[0]] = pair[1] }
        }
        switch name {
        case "multisplit", "fakedsplit":
            if let pos = fields["pos"] { addSplit(pos) }
        case "hostfakesplit":
            if let host = fields["host"], !host.isEmpty {
                addSplit("host+1,midsld")
                notes.append(String(localized: "The fake host “\(host)” is replaced by a split around the real host name.", bundle: .main))
            } else {
                addSplit("host+1,midsld")
            }
        case "multidisorder", "disorder":
            add("--disorder")
            sawDisorder = true
            if let pos = fields["pos"] { addSplit(pos) }
        case "fake":
            notes.append(String(localized: "Fake payloads are replaced by tpws splits/disorder.", bundle: .main))
        case "syndata":
            notes.append(String(localized: "syndata sends data in the SYN and cannot run through SOCKS5.", bundle: .main))
            add("--disorder")
            sawDisorder = true
        case "oob":
            add("--oob")
            sawOob = true
        case "tlsrec":
            add("--tlsrec=sniext+1")
            sawTLS = true
        case "udplen", "send", "quic_upgrade":
            notes.append(String(localized: "UDP desync is handled by the UDP relay, not by tpws.", bundle: .main))
        default:
            break
        }
    }

    private static func unique(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        return lines.filter { seen.insert($0).inserted }
    }
}

extension StrategyCheck {
    nonisolated static let maximumSplits = 16

    /// tpws `--filter-tcp`: a comma list of ports and ranges.
    nonisolated static func isPortList(_ value: String) -> Bool {
        !value.isEmpty && value.split(separator: ",").allSatisfy { isPortFilter(String($0)) }
    }
}
