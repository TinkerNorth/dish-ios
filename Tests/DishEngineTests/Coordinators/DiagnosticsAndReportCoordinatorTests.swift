// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest
@testable import DishEngine

/// A model whose diagnostics tick, its rate clock and its pasteboard the
/// test drives, over a LAN with nothing on it.
@MainActor
private struct DiagnosedModel {
    let container: AppContainer
    let source: FakeControllerSource
    let ticker = ManualTicker()
    let uptime = ManualUptime()
    let pasteboard = RecordedPasteboard()

    init(_ test: XCTestCase, pads: [ControllerSlot] = []) throws {
        let defaults = try TestDefaults.fresh(test)
        source = FakeControllerSource(slots: pads)
        var seams = AppContainerSeams()
        seams.diagnostics = DiagnosticsSource(ticker: ticker, clockUs: uptime.readMicroseconds)
        seams.pasteboard = pasteboard
        container = AppContainer(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: DevicePreferenceStore(defaults: defaults),
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: ClockSource(ticker: ManualTicker(), now: Date.init),
            localNetwork: RecordedLocalNetworkAccess(),
            pads: ControllerStack(source: source, defaults: defaults),
            network: TestNetwork.stack(defaults: defaults),
            tips: RecordedTipStore(shelf: .success([])),
            motionSensor: FakeMotionSensor(),
            resendTicker: ManualTicker(),
            controllerDb: .offline(defaults: defaults),
            seams: seams
        )
    }

    var snapshot: DiagnosticsSnapshot {
        container.shellFacts.diagnostics
    }

    var events: [DiagnosticsEvent] {
        container.shellFacts.diagnosticsEvents
    }
}

extension ManualUptime {
    func readMicroseconds() -> UInt64 {
        nanoseconds / 1000
    }
}

/// Diagnostics through the model: the source reads a snapshot and ticks
/// only while its page shows, the rates come off the pads' records, Copy
/// reaches the pasteboard seam, and the flight recorder follows the
/// controllers as they come.
@MainActor
final class DiagnosticsAndReportCoordinatorTests: XCTestCase {

    private static let dualSense = ControllerSlot(
        id: "pad",
        name: "DualSense Wireless Controller",
        link: .usbC,
        capabilities: ControllerCapabilities(hasMotion: true, hasRumble: true, hasBattery: true),
        battery: BatteryReading(level: 84, state: .discharging),
        family: .dualSense
    )

    private func settled(_ predicate: @MainActor () -> Bool) async -> Bool {
        await waitUntil(timeout: 5, predicate)
    }

    func testTheSourceIsIdleAndEmptyUntilThePageShows() throws {
        let diagnosed = try DiagnosedModel(self, pads: [Self.dualSense])
        XCTAssertEqual(diagnosed.ticker.starts, [])
        XCTAssertEqual(diagnosed.snapshot, DiagnosticsSnapshot())
    }

    func testDiagnosticsAppearingReadsASnapshotAndStartsTheTick() throws {
        let diagnosed = try DiagnosedModel(self, pads: [Self.dualSense])
        diagnosed.container.diagnosticsStore.pageAppeared(.diagnostics)
        XCTAssertEqual(diagnosed.ticker.starts, [1])
        XCTAssertEqual(diagnosed.snapshot.hosts, [], "nothing is paired")
        let pad = try XCTUnwrap(diagnosed.snapshot.pads.first)
        XCTAssertEqual(pad.controller.id, "pad")
        XCTAssertEqual(pad.controller.batteryPercent, 84)
        XCTAssertEqual(pad.rates, PadRates(reportHz: 0, motionHz: 0))
        XCTAssertNil(pad.wire, "unbound, so nothing is on the wire")
        XCTAssertNil(diagnosed.snapshot.locks, "a plain build counts no locks")
    }

    func testATickReadsEachPadsRateOffItsRecord() throws {
        let diagnosed = try DiagnosedModel(self, pads: [Self.dualSense])
        diagnosed.container.diagnosticsStore.pageAppeared(.diagnostics)
        let feed = diagnosed.source.processor.feed(for: "pad")
        for buttons in 1 ... 10 {
            feed.publish(GamepadReport(buttons: UInt16(buttons)))
        }
        diagnosed.uptime.nanoseconds += 1_000_000_000
        diagnosed.ticker.fire()
        XCTAssertEqual(diagnosed.snapshot.pads.first?.rates, PadRates(reportHz: 10, motionHz: 0))
        XCTAssertEqual(diagnosed.snapshot.pads.first?.reports, 10)
    }

    func testATickReadsEachPadsTouchRateOffItsRecord() throws {
        let diagnosed = try DiagnosedModel(self, pads: [Self.dualSense])
        diagnosed.container.diagnosticsStore.pageAppeared(.diagnostics)
        let feed = diagnosed.source.processor.feed(for: "pad")
        for _ in 0 ..< 10 {
            feed.publishTouchpad(TouchpadSample(finger0: .none, finger1: .none, buttonPressed: false))
        }
        diagnosed.uptime.nanoseconds += 1_000_000_000
        diagnosed.ticker.fire()
        XCTAssertEqual(diagnosed.snapshot.pads.first?.rates, PadRates(reportHz: 0, motionHz: 0, touchHz: 10))
    }

    func testTheControllerPageTicksTheSameSourceWhileItShows() throws {
        let diagnosed = try DiagnosedModel(self, pads: [Self.dualSense])
        diagnosed.container.diagnosticsStore.pageAppeared(.controller)
        XCTAssertEqual(diagnosed.ticker.starts, [1])
        XCTAssertEqual(diagnosed.snapshot.pads.first?.controller.id, "pad")
        diagnosed.container.diagnosticsStore.pageDisappeared(.controller)
        XCTAssertFalse(diagnosed.ticker.running)
    }

    func testDiagnosticsDisappearingStopsTheTick() throws {
        let diagnosed = try DiagnosedModel(self)
        diagnosed.container.diagnosticsStore.pageAppeared(.diagnostics)
        XCTAssertTrue(diagnosed.ticker.running)
        diagnosed.container.diagnosticsStore.pageDisappeared(.diagnostics)
        XCTAssertFalse(diagnosed.ticker.running)
    }

    func testCopyReachesThePasteboardSeam() throws {
        let diagnosed = try DiagnosedModel(self)
        diagnosed.container.diagnosticsStore.copyToPasteboard("the report")
        XCTAssertEqual(diagnosed.pasteboard.copies, ["the report"])
    }

    func testTheRecorderLogsAPadAsItComesAndGoes() async throws {
        let diagnosed = try DiagnosedModel(self)
        XCTAssertEqual(diagnosed.events, [], "nothing paired and nothing attached is an empty inventory")
        diagnosed.source.slots = [Self.dualSense]
        let attached = await settled { diagnosed.events.map(\.kind) == [.padAttached] }
        XCTAssertTrue(attached, "\(diagnosed.events)")
        XCTAssertEqual(diagnosed.events.first?.subject, "DualSense Wireless Controller")
        diagnosed.source.slots = []
        let detached = await settled { diagnosed.events.map(\.kind) == [.padAttached, .padDetached] }
        XCTAssertTrue(detached, "\(diagnosed.events)")
    }

    /// The on-screen gamepad is always one of the controllers: it never
    /// attaches or detaches, so its screens opening and closing log nothing.
    func testTheOnScreenGamepadIsNeverLoggedAsAttachedOrDetached() async throws {
        let diagnosed = try DiagnosedModel(self)
        XCTAssertEqual(diagnosed.events, [])
        diagnosed.container.playStore.openPlay(.gamepad)
        diagnosed.container.playStore.closePlay()
        let quiet = await settled { diagnosed.events.isEmpty }
        XCTAssertTrue(quiet, "\(diagnosed.events)")
    }

    func testDirectCoordinatorFactsReadoutsControllerDbAndBenchReaches() throws {
        let diagnosed = try DiagnosedModel(self, pads: [Self.dualSense])
        let coordinator = diagnosed.container.coordinators.diagnostics

        coordinator.wireDiagnostics()
        XCTAssertEqual(coordinator.reportSource.state, .idle)
        XCTAssertEqual(coordinator.hardwarePort, .usbC)
        XCTAssertEqual(coordinator.localNetworkStatus, .unknown)
        XCTAssertEqual(coordinator.diagnosticsFacts.events.map(\.kind), [.padAttached])
        XCTAssertTrue(coordinator.benchReaches.keys.contains(onScreenSlotId))
        XCTAssertNil(coordinator.livePadRates(for: "missing"))
        XCTAssertNil(coordinator.liveHostDiagnostics(for: "missing"))

        coordinator.setControllerDbChecks(false)
        XCTAssertFalse(coordinator.controllerDbFacts.status.checksEnabled)
        coordinator.checkControllerDbNow()
    }
}
