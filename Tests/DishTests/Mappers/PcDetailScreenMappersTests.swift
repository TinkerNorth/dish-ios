// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// PC detail `Screen and sound` section, D-95 Host pipeline row, and D-96
/// active-pairing continuity mapper tests.
final class PcDetailScreenMappersTests: XCTestCase {
    private func makeCastScreenFact(for pc: ConnectionFact) -> PcScreenFact {
        let apps = [
            ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop", running: true, closing: false),
            ScreenAppDto(id: "steam", kind: "steamBigPicture", name: "Steam Big Picture", running: true, closing: false)
        ]
        var response = ScreenStateResponse()
        response.apps = apps
        response.app = ScreenCurrentAppDto(id: "steam", state: "running")
        response.video = ScreenVideoLocationDto(on: "cast", target: "tv1", name: "Living room TV", sentBy: "self")
        response.audio = ScreenAudioLocationDto(on: "self", route: "device")
        var targets = ScreenTargetsResponse()
        targets.targets = [CastTargetDto(id: "tv1", name: "Living room TV")]
        return PcScreenFact(
            id: pc.id,
            pcName: pc.name,
            linkState: .connected,
            showsPlayCard: true,
            screenCapabilityPresent: true,
            screenSupported: true,
            soundSupported: true,
            screenGranted: true,
            state: response,
            targets: targets
        )
    }

    func testScreenAndSoundSectionMapsAppsCastTargetsSoundRoutesAndCastLeaveCopy() throws {
        let pc = PcFixture.pc()
        let page = pcDetailPageState(
            facts: FactsFixture.shell(paired: [pc]),
            screen: HomePlayCardsFacts(pcs: [makeCastScreenFact(for: pc)]),
            id: pc.id
        )
        guard case let .pc(detail) = page.content else {
            return XCTFail("expected pc detail")
        }
        let section = try XCTUnwrap(detail.screenAndSound)
        XCTAssertEqual(section.title, "Screen and sound")
        XCTAssertEqual(section.screenValue, "Allowed")
        XCTAssertEqual(section.liveStatus?.text, "On Living room TV")
        XCTAssertEqual(section.apps.count, 2)
        XCTAssertNil(section.apps[0].closeConfirm, "Desktop never offers Close")
        XCTAssertTrue(section.apps[1].selected)
        XCTAssertEqual(section.apps[1].closeConfirm?.title, "Close Steam Big Picture?")
        XCTAssertTrue(section.apps[1].closeConfirm?.message.contains("The picture stops on every device when it has closed.") == true)
        XCTAssertTrue(section.showOnOptions.contains { $0.title == "Living room TV" && $0.selected })
        XCTAssertTrue(section.soundOptions.contains { $0.title == "This phone" && $0.selected })
        XCTAssertNil(section.hostPipelineRow, "legacy Protocol 6 host without strategy metadata omits Host pipeline")
        XCTAssertEqual(detail.disconnectNote, "The screen stays on Living room TV.")
        XCTAssertTrue(detail.forget.message.contains("Also stops the screen on Living room TV."))
    }

    func testActivePairingBannerAppearsOnPcDetailAndFoundCardShowsPairingCode() throws {
        let server = DiscoveredServer(name: "Living Room PC", ip: "192.168.1.24", machineId: "lr")
        let pc = ConnectionFact(
            id: server.id,
            name: server.name,
            address: server.ip,
            kind: .satellite,
            state: .connecting,
            activePairingPin: "4821"
        )
        let card = pcCardState(pc, now: Date(), paired: false)
        XCTAssertEqual(card.statusText, "Pairing… · 4821")
        XCTAssertEqual(card.actionsBar.first?.title, "Show code")

        let open = OpenPairing(server: server, attempt: PairingAttempt(clientPin: "4821", phase: .awaiting, elapsedMs: 2000))
        let page = pcDetailPageState(
            paired: [pc],
            now: Date(),
            controllers: [],
            activePairing: open,
            id: pc.id
        )
        guard case let .pc(detail) = page.content else {
            return XCTFail("expected pc detail")
        }
        let banner = try XCTUnwrap(detail.activePairing)
        XCTAssertEqual(banner.code, "4821")
        XCTAssertEqual(banner.status, "Waiting · 1:58")
        XCTAssertEqual(banner.showCodeTitle, "Show code")
    }

    func testHostPipelineRowFormatsVirtualHdrSoundAndSoftwareNote() throws {
        let pc = PcFixture.pc()
        let virtualFact = makeVirtualPipelineFact(for: pc)
        let virtualSection = try XCTUnwrap(pcScreenSectionState(pc: pc, screen: virtualFact))
        XCTAssertEqual(virtualSection.hostPipelineRow?.label, "Host pipeline")
        XCTAssertEqual(virtualSection.hostPipelineRow?.value, "Virtual display · HDR10 · Virtual sound")
        XCTAssertNil(virtualSection.hostPipelineRow?.note)

        var swFact = virtualFact
        swFact.state = makeSoftwareTelemetryState()
        let swSection = try XCTUnwrap(pcScreenSectionState(pc: pc, screen: swFact))
        XCTAssertEqual(swSection.hostPipelineRow?.value, "Physical monitor · SDR · Shared speakers")
        XCTAssertEqual(swSection.hostPipelineRow?.note, "Using software encoding on the PC.")

        let swOnlyFact = PcScreenFact(
            id: pc.id,
            pcName: pc.name,
            linkState: .connected,
            screenCapabilityPresent: true,
            screenSupported: true,
            soundSupported: true,
            hostScreenCapabilities: ServerHostScreenCapabilities(supported: true, available: true, softwareEncoder: true),
            screenGranted: true
        )
        let swOnlySection = try XCTUnwrap(pcScreenSectionState(pc: pc, screen: swOnlyFact))
        XCTAssertEqual(swOnlySection.hostPipelineRow?.value, "Software encoding")
        XCTAssertEqual(swOnlySection.hostPipelineRow?.note, "Using software encoding on the PC.")
    }

    func testHostPipelineRowResolvesLocalizedD95Copy() throws {
        let pc = PcFixture.pc()
        let virtualFact = makeVirtualPipelineFact(for: pc)
        var swFact = virtualFact
        swFact.state = makeSoftwareTelemetryState()

        let deSection = try XCTUnwrap(pcScreenSectionState(pc: pc, screen: virtualFact, words: L10nFixture.language("de")))
        XCTAssertEqual(deSection.hostPipelineRow?.label, "PC-Pipeline")
        XCTAssertEqual(deSection.hostPipelineRow?.value, "Virtuelle Anzeige · HDR10 · Virtueller Ton")
        let frSection = try XCTUnwrap(pcScreenSectionState(pc: pc, screen: swFact, words: L10nFixture.language("fr")))
        XCTAssertEqual(frSection.hostPipelineRow?.label, "Chaîne du PC")
        XCTAssertEqual(frSection.hostPipelineRow?.value, "Moniteur physique · SDR · Haut-parleurs partagés")
        XCTAssertEqual(frSection.hostPipelineRow?.note, "Encodage logiciel utilisé sur le PC.")
    }

    private func makeVirtualPipelineFact(for pc: ConnectionFact) -> PcScreenFact {
        PcScreenFact(
            id: pc.id,
            pcName: pc.name,
            linkState: .connected,
            showsPlayCard: true,
            screenCapabilityPresent: true,
            screenSupported: true,
            soundSupported: true,
            hostScreenCapabilities: ServerHostScreenCapabilities(
                supported: true,
                available: true,
                strategyConfigured: "auto",
                strategyActive: "virtual_driver_encode",
                hdrMode: "auto",
                hdr10Supported: true,
                softwareEncoder: false
            ),
            hostSoundCapabilities: ServerHostSoundCapabilities(
                supported: true,
                available: true,
                strategyConfigured: "auto",
                strategyActive: "virtual_sink"
            ),
            screenGranted: true
        )
    }

    private func makeSoftwareTelemetryState() -> ScreenStateResponse {
        var state = ScreenStateResponse()
        state.stream = ScreenStreamDto(
            video: ScreenStreamVideoDto(codec: "h264", width: 1920, height: 1080, fps: 60, hdr: "sdr", displayMode: "physical_mirror"),
            audio: ScreenStreamAudioDto(soundStrategy: "loopback_shared"),
            telemetry: ScreenStreamTelemetryDto(
                hdr: "sdr",
                strategyActive: "physical_mirror",
                soundStrategyActive: "loopback_shared",
                softwareEncoder: true
            )
        )
        return state
    }
}
