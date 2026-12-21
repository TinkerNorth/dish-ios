// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The capabilities probe's DTO reads the contract's dynamic document and
/// treats every absent block as "not there".
final class ServerCapabilitiesTests: XCTestCase {

    func testTheFakeFixtureParses() throws {
        let json = FakeSatelliteRest.capabilitiesJSON(controllerAudio: false)
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(json.utf8))
        XCTAssertEqual(probe.protocolVersion, 5)
        XCTAssertEqual(probe.serverVersion, "1.6.0")
        XCTAssertEqual(probe.maxControllers, 16)
        XCTAssertEqual(probe.backendId, "fake")
        XCTAssertEqual(probe.backendAvailable, true)
        XCTAssertTrue(probe.motionAvailable)
        XCTAssertTrue(probe.host.catalog.supported)
        XCTAssertTrue(probe.host.mouseControl.available)
        XCTAssertFalse(probe.host.keyboardControl.supported)
        XCTAssertFalse(probe.controllerAudio.enabled)
        XCTAssertFalse(probe.reachable, "the stamp is the gateway's, not the body's")
    }

    func testTheFakeFixtureGrantsControllerAudioWhole() throws {
        let json = FakeSatelliteRest.capabilitiesJSON(controllerAudio: true)
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(json.utf8))
        XCTAssertTrue(probe.controllerAudioPresent)
        XCTAssertEqual(probe.controllerAudio.mic && probe.controllerAudio.speaker && probe.controllerAudio.hapticAudio, true)
    }

    func testAnOlderServerOmitsBlocksAndEachReadsAbsent() throws {
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(#"{"serverVersion":"1.2.0"}"#.utf8))
        XCTAssertEqual(probe.protocolVersion, 1, "absent means a pre-versioning satellite")
        XCTAssertNil(probe.backendId)
        XCTAssertNil(probe.backendAvailable)
        XCTAssertFalse(probe.motionAvailable)
        XCTAssertFalse(probe.host.catalog.supported, "no host block means an older satellite")
        XCTAssertEqual(probe.controllerAudio, ServerControllerAudio())
    }

    func testAnEmptyBodyIsTheDefaultDocument() throws {
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data("{}".utf8))
        XCTAssertEqual(probe, ServerCapabilitiesDTO())
        XCTAssertNil(probe.backendId)
        XCTAssertNil(probe.backendAvailable)
    }

    func testMissingDriverAndMacOSStubReadExplicitlyUnavailable() throws {
        let missingDriver = #"{"backend":{"id":"vigem","supported":true,"available":false,"errorCode":"DRIVER_NOT_INSTALLED"}}"#
        let driverProbe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(missingDriver.utf8))
        XCTAssertEqual(driverProbe.backendId, "vigem")
        XCTAssertEqual(driverProbe.backendAvailable, false)

        let macStub = #"{"backend":{"id":"none","supported":false,"available":false,"errorCode":"NOT_ENTITLED"}}"#
        let stubProbe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(macStub.utf8))
        XCTAssertEqual(stubProbe.backendId, "none")
        XCTAssertEqual(stubProbe.backendAvailable, false)
    }

    func testEmptyOrNullBackendObjectReadsNilNotFalse() throws {
        let emptyBackend = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(#"{"backend":{}}"#.utf8))
        XCTAssertNil(emptyBackend.backendId)
        XCTAssertNil(emptyBackend.backendAvailable)

        let nullBackend = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(#"{"backend":null}"#.utf8))
        XCTAssertNil(nullBackend.backendId)
        XCTAssertNil(nullBackend.backendAvailable)
    }

    func testEmptyOrAbsentBackendIdGatesBackendAvailableToNil() throws {
        let emptyIdFalse = try JSONDecoder().decode(
            ServerCapabilitiesDTO.self,
            from: Data(#"{"backend":{"id":"","available":false}}"#.utf8)
        )
        XCTAssertNil(emptyIdFalse.backendId)
        XCTAssertNil(emptyIdFalse.backendAvailable)

        let emptyIdTrue = try JSONDecoder().decode(
            ServerCapabilitiesDTO.self,
            from: Data(#"{"backend":{"id":"","available":true}}"#.utf8)
        )
        XCTAssertNil(emptyIdTrue.backendId)
        XCTAssertNil(emptyIdTrue.backendAvailable)

        let missingIdFalse = try JSONDecoder().decode(
            ServerCapabilitiesDTO.self,
            from: Data(#"{"backend":{"available":false}}"#.utf8)
        )
        XCTAssertNil(missingIdFalse.backendId)
        XCTAssertNil(missingIdFalse.backendAvailable)
    }
}
