// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A test keeps to itself: its `UserDefaults` is a suite of its own, made by
/// `TestDefaults` and removed when the test ends, never the defaults of the
/// process that runs it; and no test or production parameter default reaches
/// the real Keychain, the user's persisted pins, StoreKit, or live LAN
/// discovery by omission.
final class TestIsolationTests: XCTestCase {
    private static let helperSuffix = "/Support/TestDefaults.swift"
    private static let opensASuite = #"\bUserDefaults\s*\(\s*suiteName\b"#
    private static let standardDefaults = #"\bUserDefaults\s*\.\s*standard\b|\bUserDefaults\s*\(\s*\)"#
    private static let liveDefaultParameter = [
        #"\bUserDefaults\s*=\s*\.standard\b"#,
        #"\bKeyStore\s*=\s*KeychainKeyStore\s*\(\s*\)"#,
        #"\bInstallIdentityStore\s*=\s*KeychainInstallIdentityStore\s*\(\s*\)"#,
        #"\bCertPins\s*=\s*CertPins\s*\.\s*defaultPins\s*\(\s*\)"#,
        #"\b(?:NetworkStack\s*\.\s*Options|Options|DiscoveryPaths|WifiConnectionManager\s*\.\s*DiscoveryPaths)\s*=\s*\.live\b"#,
        #"\bTipStore\s*=\s*StoreKitTipStore\s*\(\s*\)"#,
        #"\bWakePacketSending\s*=\s*LiveWakePacketSender\s*\(\s*\)"#,
        #"\bHardwareCapabilitiesProviding\s*=\s*SystemHardwareCapabilitiesProvider\s*\(\s*\)"#,
        #"\bAudioOutputInfoProviding\s*=\s*SystemAudioOutputInfoProvider\s*\(\s*\)"#,
        #"\bMoonlightSessionEdges\s*=\s*LiveMoonlightSessionEdges\s*\(\s*\)"#,
        #"=\s*\{\s*await\s+MoonlightDiscovery\s*\.\s*discover\s*\(\s*\)\s*\}"#,
        #"\bMotionSensor\s*=\s*defaultMotionSensor\s*\(\s*\)"#,
        #"\bSteamRadioFactory\s*=\s*\{\s*CoreBluetoothRadio\s*\("#,
        #"\bBool\s*=\s*phoneHasHaptics\s*\(\s*\)"#
    ].joined(separator: "|")
    private static let testLiveKeychain = [
        #"\bKeychainKeyStore\s*\("#,
        #"\bKeychainInstallIdentityStore\s*\("#,
        #"\bMoonlightIdentityStore\s*\.\s*loadOrCreate\s*\("#
    ].joined(separator: "|")
    private static let testLiveResources = [
        #"\bCertPins\s*\.\s*defaultPins\s*\("#,
        #"\bStoreKitTipStore\s*\("#,
        #"\bNetworkStack\s*\.\s*Options\s*\.\s*live\b"#,
        #"\bnetworkOptions\s*:\s*\.live\b"#,
        #"\bDiscoveryPaths\s*\.\s*live\b"#,
        #"\bdiscovery\s*:\s*\.live\b"#,
        #"\bLiveWakePacketSender\s*\("#,
        #"\bWakeOnLan\s*\.\s*send\s*\("#,
        #"\bMoonlightDiscovery\s*\.\s*(?:discover|startContinuous)\s*\("#,
        #"\bCoreBluetoothRadio\s*\("#,
        #"\bdefaultMotionSensor\s*\("#,
        #"\bphoneHasHaptics\s*\("#,
        #"\bAppContainerSeams\s*\.\s*live\s*\("#
    ].joined(separator: "|")
    /// Dedicated edge suites that intentionally exercise real Keychain APIs
    /// (and `XCTSkip` when the environment refuses Keychain writes).
    private static let keychainEdgeSuites: Set = [
        "Tests/DishEngineTests/KeyStoreTests.swift",
        "Tests/DishEngineTests/Moonlight/MoonlightIdentityStoreTests.swift"
    ]

    private static func places(of pattern: String, in sources: [(path: String, text: String)]) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return sources.flatMap { path, text -> [String] in
            let code = SwiftLexStripper.strip(text)
            return regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
                Range(match.range, in: code).map { range in
                    "\(path):\(code[..<range.lowerBound].count { $0 == "\n" } + 1)"
                }
            }
        }
    }

    private static func testSources() throws -> [(path: String, text: String)] {
        try ["Tests", "App/UITests", "AppTV/UITests"]
            .flatMap(RepoFiles.swiftFiles(under:))
            .map { try ($0, RepoFiles.read($0)) }
    }

    private static func nonArchTestSources() throws -> [(path: String, text: String)] {
        try testSources().filter { !$0.path.hasPrefix("Tests/ArchitectureTests/") }
    }

    func testATestOpensASuiteOnlyThroughTestDefaults() throws {
        let sources = try Self.testSources()
        XCTAssertGreaterThan(sources.count, 100, "the scan must read the test targets")
        let outside = try Self.places(of: Self.opensASuite, in: sources.filter { !$0.path.hasSuffix(Self.helperSuffix) })
        XCTAssertEqual(outside, [], "make a test's defaults with TestDefaults.fresh(self): it removes the suite when the test ends")
    }

    func testNoTestReadsOrWritesTheStandardDefaults() throws {
        XCTAssertEqual(
            try Self.places(of: Self.standardDefaults, in: Self.testSources()),
            [],
            "the standard defaults belong to the process that runs the tests, and what a test writes there stays"
        )
    }

    func testNoProductionOrTestSignatureDefaultsToLiveKeychainPinsStoreKitOrDiscovery() throws {
        let allSources = try (RepoFiles.swiftFiles(under: "Sources") + RepoFiles.swiftFiles(under: "Tests"))
            .filter { !$0.hasPrefix("Tests/ArchitectureTests/") }
            .map { try ($0, RepoFiles.read($0)) }
        XCTAssertEqual(
            try Self.places(of: Self.liveDefaultParameter, in: allSources),
            [],
            "never default a parameter to real Keychain, persisted CertPins, StoreKit, UserDefaults.standard, or .live discovery"
        )
    }

    func testNoTestReachesTheRealKeychainPinsStoreKitOrLiveDiscovery() throws {
        let tests = try Self.nonArchTestSources()
        let keychainOffenders = try Self.places(
            of: Self.testLiveKeychain,
            in: tests.filter { !Self.keychainEdgeSuites.contains($0.path) }
        )
        XCTAssertEqual(
            keychainOffenders,
            [],
            "tests must use InMemoryKeyStore and isolated containers; only KeyStoreTests and MoonlightIdentityStoreTests hit Keychain"
        )
        let resourceOffenders = try Self.places(of: Self.testLiveResources, in: tests)
        XCTAssertEqual(
            resourceOffenders,
            [],
            "tests must pass CertPins(file: nil), RecordedTipStore, and .isolated / .scripted discovery"
        )
        for edge in Self.keychainEdgeSuites.sorted() {
            XCTAssertFalse(
                try Self.places(of: Self.testLiveKeychain, in: [(edge, RepoFiles.read(edge))]).isEmpty,
                "\(edge) no longer exercises the real Keychain; remove it from keychainEdgeSuites"
            )
        }
    }

    func testUITestHarnessesNeverReachLiveDiscoveryOrKeychain() throws {
        let iosHarness = try RepoFiles.read("Sources/Dish/Scene/UITestEnvironment.swift")
        let tvScene = try RepoFiles.read("Sources/DishTV/DishTVScene.swift")
        let tvHarnessRange = try XCTUnwrap(tvScene.range(of: "private struct TVUITestHarness"))
        let tvHarness = String(tvScene[tvHarnessRange.lowerBound...])
        let harnesses = [
            ("Sources/Dish/Scene/UITestEnvironment.swift", iosHarness),
            ("Sources/DishTV/DishTVScene.swift#TVUITestHarness", tvHarness)
        ]
        let forbidden = [
            #"\bdiscovery\s*:\s*\.live\b"#,
            #"\bDiscoveryPaths\s*\.\s*live\b"#,
            #"\bNetworkStack\s*\.\s*Options\s*\.\s*live\b"#,
            #"\bliveMoonlightDiscovery\s*:\s*true\b"#,
            Self.testLiveKeychain
        ].joined(separator: "|")
        XCTAssertEqual(
            try Self.places(of: forbidden, in: harnesses),
            [],
            "UI test harnesses must stay isolated from live Bonjour discovery and the simulator Keychain"
        )
    }

    func testEveryTestTargetCarriesTheSameHelperAndItRemovesWhatItMakes() throws {
        let helpers = try Self.testSources().filter { $0.path.hasSuffix(Self.helperSuffix) }
        XCTAssertEqual(
            helpers.map(\.path),
            ["DishEngineTests", "DishTVTests", "DishTests"].map { "Tests/\($0)\(Self.helperSuffix)" },
            "a test target that needs defaults carries the helper, and no other file opens a suite"
        )
        XCTAssertEqual(Set(helpers.map(\.text)).count, 1, "the helper is one text in every test target")
        let helper = try XCTUnwrap(helpers.first).text
        let opened = try Self.places(of: Self.opensASuite, in: [("helper", helper)])
        XCTAssertEqual(opened.count, 2, "it opens the suite, and once more to remove it")
        XCTAssertTrue(helper.contains("addTeardownBlock { remove(name) }"), "what it makes is removed when the test ends")
        XCTAssertTrue(helper.contains("removePersistentDomain(forName: name)"))
    }

    func testTheRulesSeeEverySpelling() throws {
        let spellings = [
            (Self.opensASuite, "let defaults = UserDefaults(suiteName: name)"),
            (Self.opensASuite, "UserDefaults( suiteName: \"x\")?.set(1, forKey: \"k\")"),
            (Self.standardDefaults, "UserDefaults.standard.set(1, forKey: \"k\")"),
            (Self.standardDefaults, "let plain = UserDefaults()"),
            (Self.standardDefaults, "Store(defaults: UserDefaults .standard)"),
            (Self.liveDefaultParameter, "keyStore: any KeyStore = KeychainKeyStore(),"),
            (Self.liveDefaultParameter, "pins: CertPins = CertPins.defaultPins(),"),
            (Self.liveDefaultParameter, "networkOptions: NetworkStack.Options = .live,"),
            (Self.liveDefaultParameter, "discovery: DiscoveryPaths = .live,"),
            (Self.liveDefaultParameter, "tips: any TipStore = StoreKitTipStore(),"),
            (Self.liveDefaultParameter, "identityStore: any InstallIdentityStore = KeychainInstallIdentityStore(),"),
            (Self.liveDefaultParameter, "wakeSender: any WakePacketSending = LiveWakePacketSender(),"),
            (Self.liveDefaultParameter, "hardwareCaps: any HardwareCapabilitiesProviding = SystemHardwareCapabilitiesProvider(),"),
            (Self.liveDefaultParameter, "audioOutput: any AudioOutputInfoProviding = SystemAudioOutputInfoProvider(),"),
            (Self.liveDefaultParameter, "edges: any MoonlightSessionEdges = LiveMoonlightSessionEdges(),"),
            (Self.liveDefaultParameter, "discover: @escaping () async -> [Host] = { await MoonlightDiscovery.discover() },"),
            (Self.liveDefaultParameter, "motionSensor: any MotionSensor = defaultMotionSensor(),"),
            (Self.liveDefaultParameter, "steamRadio: @escaping SteamRadioFactory = { CoreBluetoothRadio(events: $0, queue: $1) },"),
            (Self.liveDefaultParameter, "phoneHaptics: Bool = phoneHasHaptics(),"),
            (Self.testLiveKeychain, "let ks = KeychainKeyStore()"),
            (Self.testLiveKeychain, "let ids = KeychainInstallIdentityStore()"),
            (Self.testLiveKeychain, "let id = MoonlightIdentityStore.loadOrCreate()"),
            (Self.testLiveResources, "let opts = NetworkStack.Options.live"),
            (Self.testLiveResources, "AppContainer(defaults: d, networkOptions: .live)"),
            (Self.testLiveResources, "CertPins.defaultPins()"),
            (Self.testLiveResources, "let w = LiveWakePacketSender()"),
            (Self.testLiveResources, "WakeOnLan.send(packet, to: host)"),
            (Self.testLiveResources, "await MoonlightDiscovery.discover()"),
            (Self.testLiveResources, "let m = defaultMotionSensor()"),
            (Self.testLiveResources, "let s = AppContainerSeams.live()")
        ]
        for (pattern, spelling) in spellings {
            XCTAssertEqual(try Self.places(of: pattern, in: [("Spelling.swift", spelling)]).count, 1, spelling)
        }
        let quiet = """
        // UserDefaults(suiteName: "x"), KeychainKeyStore() and .live in a comment open nothing
        let text = "UserDefaults() KeychainKeyStore()"
        let defaults = try TestDefaults.fresh(self)
        let container = makeIsolatedContainer(defaults: defaults)
        func make(defaults: UserDefaults, keyStore: any KeyStore, options: NetworkStack.Options) {}
        """
        for pattern in [Self.opensASuite, Self.standardDefaults, Self.liveDefaultParameter, Self.testLiveKeychain, Self.testLiveResources] {
            XCTAssertEqual(try Self.places(of: pattern, in: [("Quiet.swift", quiet)]), [], "a mention opens nothing")
        }
    }
}
