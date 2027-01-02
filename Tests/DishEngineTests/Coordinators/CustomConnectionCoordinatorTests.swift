// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation
import Synchronization
import XCTest
@testable import DishEngine

/// A PC added by its address, by the coordinator alone: a probe that answers
/// what the test scripts, a pool with no socket behind it and a Moonlight
/// host that says nothing.
@MainActor
final class CustomConnectionCoordinatorTests: XCTestCase {

    /// What the probe was asked and what it answers.
    private final class ScriptedProbe: Sendable {
        private let state = Mutex<(asked: [String], answer: HostProtocolKind?)>(([], nil))

        var asked: [String] {
            state.withLock(\.asked)
        }

        func answer(_ kind: HostProtocolKind?) {
            state.withLock { $0.answer = kind }
        }

        func hit(_ kind: HostProtocolKind, host: String, port: UInt16) -> AutoProbeHit? {
            let answer = state.withLock { storage in
                storage.asked.append("\(kind) \(host):\(port)")
                return storage.answer
            }
            guard answer == kind else { return nil }
            let software: HostSoftwareKind = kind == .satellite ? .satellite : .sunshine
            return AutoProbeHit(protocolKind: kind, softwareKind: software, address: host, port: port, hostname: host)
        }

        var probe: HostAutoProbe {
            HostAutoProbe(
                satelliteProbe: { [self] in hit(.satellite, host: $0, port: $1) },
                moonlightProbe: { [self] in hit(.moonlight, host: $0, port: $1) }
            )
        }
    }

    @MainActor
    private struct Rig {
        let custom: CustomConnectionCoordinator
        let network: NetworkStack
        let pairing: PairingCoordinator
        let probe: ScriptedProbe
    }

    private func makeRig() throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let network = TestNetwork.stack(defaults: defaults)
        let screen = ScreenSessionManager.quiet()
        let onboarding = OnboardingPreferenceStore(defaults: defaults)
        let connections = ConnectionsCoordinator(network: network, onboarding: onboarding, screen: screen)
        let pairing = PairingCoordinator(network: network, device: DevicePreferenceStore(defaults: defaults))
        let probe = ScriptedProbe()
        return Rig(
            custom: CustomConnectionCoordinator(network: network, connections: connections, pairing: pairing, probe: probe.probe),
            network: network,
            pairing: pairing,
            probe: probe
        )
    }

    /// Suspends until the coordinator's state is about to change.
    private func nextChange(of custom: CustomConnectionCoordinator) async {
        await withCheckedContinuation { continuation in
            withObservationTracking {
                _ = custom.stateSource.state
            } onChange: {
                continuation.resume()
            }
        }
    }

    func testTextThatIsNoAddressAddsNothingAndAsksNobody() async throws {
        let rig = try makeRig()

        XCTAssertFalse(rig.custom.addByAddress("not a valid host"))
        XCTAssertFalse(rig.custom.connectCustomMoonlight("   "))
        XCTAssertFalse(rig.custom.probeAndConnectHost(address: "  "))
        let kind = await rig.custom.probeAndConnectHost("fd00::1")

        XCTAssertNil(kind, "a bare IPv6 literal is not probed")
        XCTAssertEqual(rig.probe.asked, [])
        XCTAssertEqual(rig.custom.stateSource.state, CustomConnectionCoordinator.CustomState())
    }

    func testAHostTheProbeFindsSpeakingMoonlightIsAddedAsOneAndSaysWhenItDoesNotAnswer() async throws {
        let rig = try makeRig()
        rig.probe.answer(.moonlight)

        let kind = await rig.custom.probeAndConnectHost(" 10.0.0.9 ")

        XCTAssertEqual(kind, .moonlight)
        XCTAssertEqual(
            Set(rig.probe.asked),
            ["satellite 10.0.0.9:\(defaultSatelliteClientPort)", "moonlight 10.0.0.9:\(MoonlightProtocol.httpPort)"]
        )
        XCTAssertEqual(
            rig.custom.addedMoonlightByAddressFact,
            AddedMoonlightByAddressFact(hostId: nil, address: "10.0.0.9", connecting: true, notAnswered: false, completed: false)
        )
        XCTAssertNil(rig.custom.addedByAddressFact)

        while rig.custom.stateSource.state.addingCustomMoonlight {
            await nextChange(of: rig.custom)
        }

        XCTAssertEqual(
            rig.custom.addedMoonlightByAddressFact,
            AddedMoonlightByAddressFact(hostId: nil, address: "10.0.0.9", connecting: false, notAnswered: true, completed: false)
        )
        XCTAssertFalse(rig.custom.hasCustomMoonlightTaskForTesting)

        rig.custom.clearAddedByAddressNotice()
        XCTAssertEqual(rig.custom.addedMoonlightByAddressFact?.notAnswered, false)
    }

    func testANamedProtocolIsTakenAtItsWordWithoutAProbe() async throws {
        let rig = try makeRig()

        let kind = await rig.custom.probeAndConnectHost("10.0.0.9", forcedProtocol: .moonlight)

        XCTAssertEqual(kind, .moonlight)
        XCTAssertEqual(rig.probe.asked, [])
        XCTAssertTrue(rig.custom.stateSource.state.addingCustomMoonlight)

        rig.custom.cancelCustomConnection()
        XCTAssertFalse(rig.custom.stateSource.state.addingCustomMoonlight)
        XCTAssertFalse(rig.custom.hasCustomMoonlightTaskForTesting, "a cancelled add leaves nothing running")
    }

    func testAPCThatIsAlreadyUpIsDoneAtOnceAndMovesSetupOn() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den")
        den.setSessionState(.live)
        var advanced: [String] = []
        rig.custom.wire { hooks in
            hooks.onAdvanceSetup = { id, kind in advanced.append("\(id) \(kind)") }
        }

        XCTAssertTrue(rig.custom.addByAddress(den.server.ip))

        XCTAssertEqual(rig.custom.addedByAddressFact, AddedByAddressFact(id: den.id, reaching: false, failure: nil, completed: true))
        XCTAssertEqual(rig.custom.resolvedCustomHostId, den.id)
        XCTAssertEqual(advanced, ["\(den.id) satellite"])
    }

    func testACancelTakesBackTheMarkOfAnAddThatWasDone() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den")
        den.setSessionState(.live)
        XCTAssertTrue(rig.custom.addByAddress(den.server.ip))

        rig.custom.cancelCustomConnection()

        XCTAssertEqual(rig.custom.addedByAddressFact, AddedByAddressFact(id: den.id, reaching: false, failure: nil, completed: false))
    }

    func testSetupTrackingAndPairingCallbacksClearOrAdvancePendingHost() throws {
        let rig = try makeRig()
        let den = rig.network.poolSatellite("den")
        var advanced: [String] = []
        rig.custom.wire { hooks in
            hooks.isOnSetupDestinationStep = { true }
            hooks.onAdvanceSetup = { id, kind in advanced.append("\(id) \(kind)") }
        }

        XCTAssertTrue(rig.custom.addByAddress(den.server.ip))
        rig.custom.handleSatellitePairingStarted(for: den.id)
        rig.custom.handleAttemptFailed(for: den.id)
        rig.custom.handlePairingCancelled(for: den.id)
        rig.custom.resolvePendingCustomSatellites()
        rig.custom.handleMoonlightPaired(hostId: "moonlight:10.0.0.9")
        rig.custom.clearPendingSetupTracking()
        XCTAssertEqual(rig.custom.resolvedCustomHostId, den.id)
        XCTAssertTrue(advanced.isEmpty)
    }
}
