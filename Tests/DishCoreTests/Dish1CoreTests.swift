// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore

final class Dish1CoreTests: XCTestCase {

    func testProtocolV5ConstantsAndPointerPayloadByteParity() {
        XCTAssertEqual(ProtocolConstants.protocolVersion, 8)
        XCTAssertEqual(ProtocolConstants.protocolVersionMin, 1)
        XCTAssertTrue(ProtocolConstants.settledSpeaksV5(5))
        XCTAssertFalse(ProtocolConstants.settledSpeaksV5(4))
        XCTAssertTrue(ProtocolConstants.settledSpeaksV6(6))
        XCTAssertFalse(ProtocolConstants.settledSpeaksV6(5))
        XCTAssertEqual(ProtocolConstants.msgPointer, 0x0016)
        XCTAssertEqual(ProtocolConstants.msgPointerRefused, 0x0017)
        XCTAssertEqual(ProtocolConstants.msgScreenState, 0x0018)
        XCTAssertEqual(ProtocolConstants.hostDenyDisabledByHost, "disabledByHost")
        XCTAssertEqual(ProtocolConstants.hostDenyNotSupported, "notSupported")

        let sample = TouchpadSample(
            finger0: TouchpadFinger(active: true, id: 1, x: 960, y: 470),
            finger1: .none,
            buttonPressed: true,
            rightPressed: false,
            scrollV: -120
        )
        let v5Payload = Encoders.sessionPointerPayload(sample: sample, eventTimeMs: 42000)
        let slotPayload = Encoders.pointerPayload(controllerIndex: 3, sample: sample, eventTimeMs: 42000)
        XCTAssertEqual(v5Payload.count, ProtocolConstants.pointerPayloadBytes)
        XCTAssertEqual(v5Payload.count, 18)
        XCTAssertEqual(slotPayload.count, 19)
        XCTAssertEqual(v5Payload, Data(slotPayload.dropFirst()), "MSG_POINTER payload must match MSG_TOUCHPAD after ctrlIdx byte-for-byte")

        XCTAssertEqual(PointerRefusedCommand.parse(Data([0])), PointerRefusedCommand(state: 0))
        XCTAssertEqual(PointerRefusedCommand.parse(Data([0]))?.isRefused, false)
        XCTAssertEqual(PointerRefusedCommand.parse(Data([1])), PointerRefusedCommand(state: 1))
        XCTAssertEqual(PointerRefusedCommand.parse(Data([1]))?.isRefused, true)
        XCTAssertNil(PointerRefusedCommand.parse(Data()), "empty MSG_POINTER_REFUSED payload must be rejected")
        XCTAssertNil(PointerRefusedCommand.parse(Data([1, 0])), "oversized MSG_POINTER_REFUSED payload must be rejected")
        XCTAssertNil(PointerRefusedCommand.parse(Data([2])), "undefined MSG_POINTER_REFUSED state > 1 must be rejected")
        XCTAssertNil(PointerRefusedCommand.parse(Data([255])), "undefined MSG_POINTER_REFUSED state 0xFF must be rejected")
    }

    func testSatelliteSlotsSupportsSixteenDynamicSlotsAndPrivacyElsewhere() {
        XCTAssertEqual(SatelliteSlots.maxPerSatellite, 16)
        XCTAssertEqual(SatelliteSlots.maxPerMoonlight, 4)
        XCTAssertEqual(SatelliteSlots.lowestFreeIndex(taken: Set(0 ..< 15), maxSlots: 16), 15)
        XCTAssertNil(SatelliteSlots.lowestFreeIndex(taken: Set(0 ..< 16), maxSlots: 16))
        XCTAssertNil(SatelliteSlots.lowestFreeIndex(taken: Set(0 ..< 4), maxSlots: 4))
        XCTAssertEqual(SatelliteSlots.elsewhereSlots(totalActive: 7, activeBitmap: 0b0010_0101), 4)
        XCTAssertEqual(SatelliteSlots.elsewhereSlots(totalActive: 1, activeBitmap: 0b0111), 0)
    }

    func testCapabilitySolverExtendedButtonsAndIosAudioExclusion() {
        XCTAssertFalse(CapFeature.iosFeatures.contains(.mic))
        XCTAssertFalse(CapFeature.iosFeatures.contains(.speaker))
        XCTAssertTrue(CapFeature.iosFeatures.contains(.extendedButtons))

        var inputs = CapabilityInputs()
        inputs.padExtendedButtons = true
        inputs.typeResolved = true
        inputs.typeExtendedButtons = true
        inputs.hostResolved = true
        let solved = Dictionary(uniqueKeysWithValues: solveCapabilities(inputs).map { ($0.feature, $0) })
        XCTAssertEqual(solved[.extendedButtons]?.verdict, .available)

        inputs.typeExtendedButtons = false
        let missingType = Dictionary(uniqueKeysWithValues: solveCapabilities(inputs).map { ($0.feature, $0) })
        XCTAssertEqual(missingType[.extendedButtons]?.verdict, .unavailable)
        XCTAssertEqual(missingType[.extendedButtons]?.failingLayer, .type)
    }

    func testOledDriftHalton23AndTenSecondWakeHintFade() {
        XCTAssertEqual(OledDrift.stepIntervalMs, 2000)
        XCTAssertEqual(OledDrift.wakeHintFadeDurationMs, 10000)
        let first = OledDrift.normalizedOffset(step: 1)
        let second = OledDrift.normalizedOffset(step: 2)
        let third = OledDrift.normalizedOffset(step: 3)
        XCTAssertNotEqual(first.x, second.x)
        XCTAssertNotEqual(second.y, third.y)
        for step in 0 ..< 50 {
            let offset = OledDrift.normalizedOffset(step: step)
            XCTAssertGreaterThanOrEqual(offset.x, -1.0)
            XCTAssertLessThanOrEqual(offset.x, 1.0)
            XCTAssertGreaterThanOrEqual(offset.y, -1.0)
            XCTAssertLessThanOrEqual(offset.y, 1.0)
        }
        XCTAssertEqual(OledDrift.wakeHintOpacity(elapsedMs: 0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(OledDrift.wakeHintOpacity(elapsedMs: 9000), 0.5, accuracy: 0.0001)
        XCTAssertEqual(OledDrift.wakeHintOpacity(elapsedMs: 10000), 0.0, accuracy: 0.0001)
        XCTAssertEqual(OledDrift.wakeHintOpacity(elapsedMs: 25000), 0.0, accuracy: 0.0001)
    }

    func testAddressParserSupportsIpv4DnsBracketedIpv6AndRejectsBareIpv6() {
        XCTAssertEqual(
            parseHostAddress("192.168.1.50"),
            .valid(ParsedHostAddress(host: "192.168.1.50", httpPort: nil, udpPort: nil, isIPv6: false))
        )
        XCTAssertEqual(
            parseHostAddress("livingroom.local:9444", udpPortText: "9888"),
            .valid(ParsedHostAddress(host: "livingroom.local", httpPort: 9444, udpPort: 9888, isIPv6: false))
        )
        XCTAssertEqual(
            parseHostAddress("[fd00::1]:9445"),
            .valid(ParsedHostAddress(host: "fd00::1", httpPort: 9445, udpPort: nil, isIPv6: true))
        )
        XCTAssertEqual(parseHostAddress("fd00::1"), .invalid(.unbracketedIPv6))
        XCTAssertEqual(parseHostAddress("192.168.1.50:99999"), .invalid(.invalidPort))
    }

    func testAnAddressIsShownForEditingTheWayItIsTyped() {
        XCTAssertEqual(formatEditableAddress(host: "192.168.1.50", port: 9443, defaultPort: 9443), "192.168.1.50")
        XCTAssertEqual(formatEditableAddress(host: "livingroom.local", port: 9444, defaultPort: 9443), "livingroom.local:9444")
        XCTAssertEqual(formatEditableAddress(host: "fd00::1", port: 9443, defaultPort: 9443), "[fd00::1]")
        XCTAssertEqual(formatEditableAddress(host: "[fd00::1]", port: 9445, defaultPort: 9443), "[fd00::1]:9445")
        XCTAssertEqual(
            parseHostAddress(formatEditableAddress(host: "fd00::1", port: 9445, defaultPort: 9443)),
            .valid(ParsedHostAddress(host: "fd00::1", httpPort: 9445, udpPort: nil, isIPv6: true)),
            "what the field shows parses back to the same host and port"
        )

        XCTAssertEqual(moonlightAddress(from: "  10.0.0.9\n"), "10.0.0.9")
        XCTAssertNil(moonlightAddress(from: " \n"))
    }

    func testFiveCanonicalPadSkinsAndArrangementClamping() {
        XCTAssertEqual(PadSkin.allCases.count, 5)
        XCTAssertTrue(PadSkin.playStation.hasLightbar)
        XCTAssertFalse(PadSkin.playStation.hasMicMuteButton)
        XCTAssertTrue(PadSkin.dualSense.hasLightbar)
        XCTAssertTrue(PadSkin.dualSense.hasMicMuteButton)
        XCTAssertFalse(PadSkin.xbox.hasLightbar)
        XCTAssertFalse(PadSkin.xbox360.hasLightbar)
        XCTAssertFalse(PadSkin.switchPro.hasLightbar)

        let clamped = PadClusterLayout(offsetX: 500.0, offsetY: -500.0, scale: 9.0, visible: false)
        XCTAssertEqual(clamped.offsetX, PadClusterLayout.maxOffset)
        XCTAssertEqual(clamped.offsetY, -PadClusterLayout.maxOffset)
        XCTAssertEqual(clamped.scale, PadClusterLayout.maxScale)
        XCTAssertFalse(clamped.visible)
    }
}
