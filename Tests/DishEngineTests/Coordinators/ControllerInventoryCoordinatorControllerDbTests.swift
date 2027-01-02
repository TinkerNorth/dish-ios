// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The controller database through the model: a Steam Controller over
/// Bluetooth carries its record and the issues it shows here, a pad
/// GameController reads carries none, the check is armed at launch and
/// only in the foreground, and Settings' intents reach the store.
@MainActor
final class ControllerInventoryCoordinatorControllerDbTests: XCTestCase {

    private static let steam2026 = ControllerSlot(
        id: "ble:pad",
        name: "Valve Steam Controller (2026, Bluetooth)",
        capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasExtendedButtons: true),
        trackpads: .twoPads,
        source: .bluetooth(vendorId: 0x28DE, productId: 0x1303)
    )

    private static let unknownOverBluetooth = ControllerSlot(
        id: "ble:other",
        name: "A pad",
        source: .bluetooth(vendorId: 0x1234, productId: 0x5678)
    )

    private static let xbox = ControllerSlot(
        id: "gc:Xbox Wireless Controller:Xbox One",
        name: "Xbox Wireless Controller",
        capabilities: ControllerCapabilities(hasRumble: true, hasBattery: true),
        family: .xbox,
        source: .gameController(category: "Xbox One")
    )

    private let gateway = ScriptedControllerDbGateway()
    private let ticker = ManualTicker()
    private let mailer = RecordedDiagnosticsMailer()
    private var folder: URL!
    private var diagnosticsFolder: URL!
    private var controllerDb: ControllerDbStore?

    override func setUp() async throws {
        folder = freshCacheFolder(self)
        diagnosticsFolder = freshCacheFolder(self)
    }

    private func makeContainer(_ pads: [ControllerSlot], cached: [String: Data]? = nil) throws -> AppContainer {
        let defaults = try TestDefaults.fresh(self)
        let cache = ControllerDbCache(directory: folder)
        if let cached {
            XCTAssertTrue(cache.replaceAll(cached))
        }
        let store = ControllerDbStore(
            bundled: BundledControllerDb.load() ?? .empty,
            cache: cache,
            gateway: gateway,
            preferences: ControllerDbPreferenceStore(defaults: defaults),
            ticker: ticker
        )
        controllerDb = store
        var seams = AppContainerSeams()
        seams.diagnostics = DiagnosticsSource(ticker: ManualTicker())
        seams.identity = DeviceIdentity(appVersion: "1.1.0", appBuild: "7", model: "iPhone18,1", systemVersion: "26.1")
        seams.mailer = mailer
        seams.diagnosticsFolder = diagnosticsFolder
        return AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: RecordedLocalNetworkAccess(),
            pads: ControllerStack(source: FakeControllerSource(slots: pads), defaults: defaults),
            network: TestNetwork.stack(defaults: defaults),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: store,
            seams: seams
        )
    }

    private func fact(_ container: AppContainer, _ id: String) throws -> ControllerFact {
        try XCTUnwrap(container.controllersStore.controllersFacts.controllers.first { $0.id == id })
    }

    // MARK: - A pad's record

    func testASteamControllerOverBluetoothCarriesItsRecord() throws {
        let container = try makeContainer([Self.steam2026])
        let record = try fact(container, Self.steam2026.id).record
        XCTAssertEqual(record, ControllerRecordFact(id: "valve-steam-controller-2026-bluetooth", verification: .verified))
        XCTAssertEqual(try fact(container, Self.steam2026.id).source, .bluetooth(vendorId: 0x28DE, productId: 0x1303))
    }

    func testAPadGameControllerReadsCarriesNoRecord() throws {
        let container = try makeContainer([Self.xbox])
        XCTAssertNil(try fact(container, Self.xbox.id).record)
        XCTAssertEqual(try fact(container, Self.xbox.id).source, .gameController(category: "Xbox One"))
    }

    func testAPadOverBluetoothTheDatabaseDoesNotKnowCarriesNoRecord() throws {
        XCTAssertNil(try fact(makeContainer([Self.unknownOverBluetooth]), Self.unknownOverBluetooth.id).record)
    }

    func testAPadShowsOnlyTheIssuesOnBluetooth() throws {
        let container = try makeContainer([Self.steam2026], cached: ControllerDbFixtures.publishedFiles(version: 2))
        let record = try XCTUnwrap(fact(container, Self.steam2026.id).record)
        XCTAssertEqual(record.issues.map(\.id), ["triton-ble-lag"], "the USB issue is not this pad's")
    }

    func testTheFactsCarryTheStatusAndTheStringsInForce() throws {
        let container = try makeContainer([], cached: ControllerDbFixtures.publishedFiles(version: 2))
        let facts = container.shellFacts.controllerDb
        XCTAssertEqual(facts.status.activeVersion, 2)
        XCTAssertEqual(facts.status.source, .cache)
        XCTAssertEqual(facts.strings.issueTitle("triton-ble-lag", locale: "de"), "Eingaben kommen spät an")
    }

    // MARK: - The schedule and Settings

    func testTheCheckIsArmedAtLaunchAndOnlyInTheForeground() throws {
        let container = try makeContainer([])
        XCTAssertEqual(ticker.starts, [10])
        container.enteredBackground()
        XCTAssertFalse(ticker.running)
        container.enteredForeground()
        XCTAssertTrue(ticker.running)
    }

    func testTheSwitchIsSettingsIntent() throws {
        let container = try makeContainer([])
        container.settingsStore.setControllerDbChecks(false)
        XCTAssertFalse(container.settingsStore.controllerDbFacts.status.checksEnabled)
        XCTAssertFalse(ticker.running)
    }

    func testCheckNowIsSettingsIntent() async throws {
        let container = try makeContainer([])
        container.settingsStore.checkControllerDbNow()
        await controllerDb?.settle()
        XCTAssertEqual(gateway.requests, [.manifest(etag: nil)])
        XCTAssertEqual(container.settingsStore.controllerDbFacts.status.lastCheckResult, .offline)
    }
}
