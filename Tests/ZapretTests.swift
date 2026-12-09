import XCTest
@testable import Zapret

@MainActor
final class StrategyCatalogTests: XCTestCase {
    func testEveryPresetIsValidTpws() {
        for preset in Preset.all {
            XCTAssertTrue(StrategyCheck.isValid(preset.arguments),
                          "\(preset.id) general: \(StrategyCheck.issues(preset.arguments))")
            XCTAssertTrue(StrategyCheck.isValid(preset.googleArguments),
                          "\(preset.id) google: \(StrategyCheck.issues(preset.googleArguments))")
        }
    }

    func testEveryProfileHasATechnique() {
        for preset in Preset.all {
            XCTAssertFalse(preset.arguments.isEmpty, "\(preset.id) has no flags")
            XCTAssertFalse(preset.blurb.isEmpty, "\(preset.id) has no description")
        }
    }

    func testAllFlowsealFilesAreRepresented() {
        let expected = [
            "general.bat", "general (ALT).bat", "general (ALT2).bat", "general (ALT3).bat",
            "general (ALT4).bat", "general (ALT5).bat", "general (ALT6).bat", "general (ALT7).bat",
            "general (ALT8).bat", "general (ALT9).bat", "general (ALT10).bat", "general (ALT11).bat",
            "general (ALT12).bat", "general (ALT13).bat", "general (ALT14).bat", "general (EXP).bat",
            "general (FAKE TLS AUTO).bat", "general (FAKE TLS AUTO ALT).bat",
            "general (FAKE TLS AUTO ALT2).bat", "general (FAKE TLS AUTO ALT3).bat",
            "general (FAKE TLS AUTO ALT4).bat", "general (SIMPLE FAKE).bat",
            "general (SIMPLE FAKE ALT).bat", "general (SIMPLE FAKE ALT2).bat",
        ]
        let present = Set(Preset.all.compactMap(\.originFile))
        for file in expected {
            XCTAssertTrue(present.contains(file), "missing \(file)")
        }
    }

    func testGoogleVariantOnlyWhereItDiffers() {
        for preset in Preset.all {
            if preset.hasGoogleVariant {
                XCTAssertNotEqual(preset.googleArguments, preset.arguments)
            } else {
                XCTAssertEqual(preset.googleArguments, preset.arguments)
            }
        }
    }

    func testDefaultPresetExists() {
        XCTAssertNotNil(Preset.with(id: Preset.defaultID))
    }

    func testIDsAreUnique() {
        XCTAssertEqual(Set(Preset.all.map(\.id)).count, Preset.all.count)
    }

    func testQuickScanIsASubset() {
        let all = Set(Preset.all.map(\.id))
        XCTAssertFalse(Preset.quickScan.isEmpty)
        for preset in Preset.quickScan {
            XCTAssertTrue(all.contains(preset.id))
        }
    }
}

@MainActor
final class StrategyImportTests: XCTestCase {
    func testOldWinwsLineBecomesValidTpws() throws {
        let line = "winws --dpi-desync=multisplit --dpi-desync-split-pos=1,midsld --dpi-desync-fooling=md5sig --filter-tcp=80,443"
        let result = try XCTUnwrap(StrategyImport.parse(line))
        XCTAssertTrue(StrategyCheck.isValid(result.arguments))
        XCTAssertTrue(result.arguments.contains("--split-pos=1,midsld"))
        XCTAssertTrue(result.arguments.contains("--filter-tcp=80,443"))
        XCTAssertTrue(result.notes.contains { $0.localizedCaseInsensitiveContains("fooling") })
    }

    func testLuaMultisplitBecomesSplit() throws {
        let line = "--lua-desync=multisplit:pos=1,sld+2,endhost-1:seqovl=600"
        let result = try XCTUnwrap(StrategyImport.parse(line))
        XCTAssertTrue(StrategyCheck.isValid(result.arguments))
        XCTAssertTrue(result.arguments.contains("--split-pos=1,sld+2,endhost-1"))
    }

    func testHostFakeSplitBecomesHostSplit() throws {
        let line = "--lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000"
        let result = try XCTUnwrap(StrategyImport.parse(line))
        XCTAssertTrue(StrategyCheck.isValid(result.arguments))
        XCTAssertTrue(result.arguments.contains("--split-pos=host+1,midsld"))
    }

    func testOobAndDisorderAreSeparated() throws {
        let line = "--lua-desync=fake:blob=x --lua-desync=multidisorder:pos=1 --lua-desync=oob"
        let result = try XCTUnwrap(StrategyImport.parse(line))
        XCTAssertTrue(StrategyCheck.isValid(result.arguments))
        XCTAssertFalse(result.arguments.contains("--oob"))
        XCTAssertTrue(result.arguments.contains("--disorder"))
    }

    func testNativeTpwsIsKept() throws {
        let result = try XCTUnwrap(StrategyImport.parse("--tlsrec=sniext+1 --split-pos=1,midsld"))
        XCTAssertTrue(result.isNative)
        XCTAssertEqual(result.arguments, ["--tlsrec=sniext+1", "--split-pos=1,midsld"])
    }

    func testGarbageIsRejected() {
        XCTAssertNil(StrategyImport.parse(""))
        XCTAssertNil(StrategyImport.parse("rm -rf /"))
    }
}

@MainActor
final class TunnelConfigTests: XCTestCase {
    func testGoogleProfileComesFirstInAllSites() {
        var lists = TunnelLists()
        lists.googleHostlists = ["lists/google.txt"]
        let config = TunnelConfig(strategy: ["--split-pos=1"],
                                  googleStrategy: ["--disorder"],
                                  scope: .allSites, dns: .cloudflare,
                                  hasHostlist: false, hasExcludes: false, lists: lists)
        let args = config.tpwsArguments
        let google = args.firstIndex { $0.contains("google.txt") }
        let new = args.firstIndex { $0 == "--new" }
        XCTAssertNotNil(google)
        XCTAssertNotNil(new)
        XCTAssertLessThan(google ?? .max, new ?? .max)
        XCTAssertTrue(args.contains("--disorder"))
        XCTAssertTrue(args.contains("--split-pos=1"))
    }

    func testEmptyListOnlyProducesNoProfiles() {
        let config = TunnelConfig(strategy: ["--split-pos=1"], scope: .listOnly,
                                  dns: .cloudflare, hasHostlist: false, hasExcludes: false)
        let args = config.tpwsArguments
        XCTAssertFalse(args.contains("--split-pos=1"))
        XCTAssertFalse(args.contains("--new"))
        XCTAssertTrue(args.contains("--socks"))
    }

    func testExcludesAreInEveryProfile() {
        var lists = TunnelLists()
        lists.hostlistExcludes = ["lists/exclude.txt"]
        let config = TunnelConfig(strategy: ["--split-pos=1"], scope: .allSites,
                                  dns: .cloudflare, hasHostlist: false, hasExcludes: true,
                                  lists: lists)
        let args = config.tpwsArguments
        let excludeCount = args.filter { $0.hasPrefix("--hostlist-exclude=") }.count
        XCTAssertEqual(excludeCount, 2) // Never Touch + subscribed
    }

    func testTotallyEmptyConfigStillStartsWithTpws() {
        let config = TunnelConfig(strategy: [], scope: .listOnly, dns: .system,
                                  hasHostlist: false, hasExcludes: false)
        XCTAssertEqual(config.tpwsArguments.first, "tpws")
        XCTAssertTrue(config.tpwsArguments.contains("--socks"))
    }

    func testUDPConfigIsCarried() {
        var udp = UDPConfig()
        udp.mode = .blockQuic
        udp.ttl = 12
        let config = TunnelConfig(strategy: ["--disorder"], scope: .allSites,
                                  dns: .adguard, hasHostlist: false, hasExcludes: false, udp: udp)
        XCTAssertEqual(config.udp.mode, .blockQuic)
        XCTAssertEqual(config.udp.ttl, 12)
        XCTAssertEqual(config.dns, .adguard)
    }

    func testVersionRoundTrip() throws {
        let config = TunnelConfig(strategy: ["--disorder"], scope: .allSites,
                                  dns: .quad9, hasHostlist: false, hasExcludes: false)
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(TunnelConfig.self, from: data)
        XCTAssertEqual(decoded.version, TunnelConfig.currentVersion)
        XCTAssertEqual(decoded, config)
    }
}

@MainActor
final class UDPConfigTests: XCTestCase {
    func testDefaultTTLIsSmall() {
        XCTAssertEqual(UDPConfig().ttl, 8)
        XCTAssertEqual(UDPConfig().clampedTTL, 8)
    }

    func testTolerantDecoding() throws {
        let decoded = try JSONDecoder().decode(UDPConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.mode, .fake)
        XCTAssertTrue(decoded.quicFake)
        XCTAssertTrue(decoded.discordVoice)
        XCTAssertFalse(decoded.gameFilter)
    }

    func testClamping() {
        var config = UDPConfig()
        config.ttl = 0
        config.repeats = 100
        config.padMin = 10
        config.padMax = 9000
        XCTAssertEqual(config.clampedTTL, 1)
        XCTAssertEqual(config.clampedRepeats, 20)
        XCTAssertEqual(config.clampedPadMin, 64)
        XCTAssertEqual(config.clampedPadMax, 1500)
    }

    func testModes() {
        XCTAssertTrue(UDPMode.fake.runsRelay)
        XCTAssertTrue(UDPMode.fake.usesFakes)
        XCTAssertFalse(UDPMode.direct.usesFakes)
        XCTAssertTrue(UDPMode.blockQuic.runsRelay)
        XCTAssertFalse(UDPMode.off.runsRelay)
    }
}

@MainActor
final class DomainTests: XCTestCase {
    func testStrictPrefixSurvives() {
        XCTAssertEqual(Domains.normalize("^DNS.Google"), "^dns.google")
        XCTAssertEqual(Domains.normalize("https://www.YouTube.com/watch?q=1"), "youtube.com")
        XCTAssertNil(Domains.normalize("^"))
    }
}

@MainActor
final class TunnelStatusTests: XCTestCase {
    func testMissingFieldsDecodeAsDefaults() throws {
        let status = try JSONDecoder().decode(TunnelStatus.self, from: Data("{\"txPackets\":4}".utf8))
        XCTAssertEqual(status.txPackets, 4)
        XCTAssertEqual(status.udpPacketsIn, 0)
        XCTAssertFalse(status.udpRunning)
    }
}

@MainActor
final class StrategyOptionsTests: XCTestCase {
    func testRoundTrip() {
        let source = "--filter-tcp=443 --tlsrec=sniext+1 --split-pos=1,midsld --disorder --hostcase"
        let options = StrategyOptions(commandLine: source)
        XCTAssertEqual(options.commandLine, source)
    }

    func testSecondProfileStaysVerbatim() {
        let source = "--split-pos=1 --new --filter-tcp=80 --hostcase"
        let options = StrategyOptions(commandLine: source)
        XCTAssertTrue(options.hasSecondProfile)
        XCTAssertEqual(options.commandLine, source)
    }
}
