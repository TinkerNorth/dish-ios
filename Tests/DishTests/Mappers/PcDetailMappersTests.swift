// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// The PCs and controllers a PC page test draws.
private enum PcFixture {
    static let yesterday = FactsFixture.now.addingTimeInterval(-86400)
    static let pad = ControllerFact(id: "pad", name: "DualSense", link: .usbC, batteryPercent: 84, destination: nil)
    static let onScreen = ControllerFact(id: onScreenSlotId, name: "", link: .onScreen, batteryPercent: nil, destination: nil)

    static func pc(
        id: String = "lr",
        name: String = "Living Room PC",
        state: ConnectionState = .online(latencyMs: 4, controllers: 2),
        bound: [String] = ["pad", onScreenSlotId],
        version: String? = "2.1.11",
        protocolVersion: Int? = 3,
        features: SatelliteFeaturesFact? = SatelliteFeaturesFact(motion: true, rumble: true)
    ) -> ConnectionFact {
        ConnectionFact(
            id: id,
            name: name,
            address: "192.168.1.24",
            kind: .satellite,
            state: state,
            boundControllerIds: bound,
            satelliteVersion: version,
            protocolVersion: protocolVersion,
            features: features
        )
    }

    static func page(_ pc: ConnectionFact, controllers: [ControllerFact] = [pad, onScreen]) -> PcDetailPageState {
        pcDetailPageState(facts: FactsFixture.shell(controllers: controllers, paired: [pc]), id: pc.id)
    }

    static func detail(_ pc: ConnectionFact, controllers: [ControllerFact] = [pad, onScreen]) -> PcDetailState? {
        guard case let .pc(detail) = page(pc, controllers: controllers).content else { return nil }
        return detail
    }

    static func carried(_ column: CarryColumn) -> [String] {
        column.rows.filter(\.carried).map(\.title)
    }
}

/// A PC's page (D2): the status card, what it carries, the controllers
/// bound to it, its actions, and Forget This PC asking first.
final class PcDetailMappersTests: XCTestCase {

    func testDriverFailureReplacesLiveLatencyOnBothTheCardAndThePage() throws {
        let pc = ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.24",
            kind: .satellite,
            state: .online(latencyMs: 4, controllers: 0),
            backendUnavailable: true
        )
        let card = pcCardState(pc, now: FactsFixture.now, paired: true)
        let detail = try XCTUnwrap(PcFixture.detail(pc))
        XCTAssertEqual(card.statusText, "Virtual controllers · unavailable")
        XCTAssertEqual(card.mark, .dot(DishTheme.warning))
        XCTAssertEqual(card.statusColor, DishTheme.warning)
        XCTAssertFalse(card.showsLiveLatency)
        XCTAssertEqual(detail.status.line, card.statusText)
        XCTAssertEqual(detail.status.mark, card.mark)
        XCTAssertEqual(detail.status.lineColor, DishTheme.warning)
        XCTAssertFalse(detail.showsLiveLatency)
        XCTAssertTrue(pcCardState(PcFixture.pc(bound: []), now: FactsFixture.now, paired: true).showsLiveLatency)
    }

    func testThePageIsTitledByThePCAndAStatusCardNamesItsLinkVersionProtocolAndAddress() throws {
        let page = PcFixture.page(PcFixture.pc())
        XCTAssertEqual(page.title, "Living Room PC")
        let detail = try XCTUnwrap(PcFixture.detail(PcFixture.pc()))
        XCTAssertEqual(detail.id, "lr")
        XCTAssertEqual(detail.status, PcStatusState(
            symbol: satelliteSymbol,
            line: "Online · 4 ms",
            lineColor: DishTheme.muted,
            mark: .dot(DishTheme.success),
            detail: "Satellite 2.1.11 · Protocol 3 · 192.168.1.24"
        ))
    }

    func testAnOfflinePCSaysWhenItWasSeenAndShowsOnlyWhatItKnows() throws {
        let pc = PcFixture.pc(state: .offline(lastSeen: PcFixture.yesterday), bound: [], version: nil, protocolVersion: nil, features: nil)
        let detail = try XCTUnwrap(PcFixture.detail(pc))
        XCTAssertEqual(detail.status.line, "Offline · seen yesterday")
        XCTAssertEqual(detail.status.mark, .dot(DishTheme.muted))
        XCTAssertEqual(detail.status.detail, "192.168.1.24")
        XCTAssertNil(detail.carries, "nothing probed yet")
        let never = PcFixture.pc(state: .offline(lastSeen: nil), version: "2.1.11", protocolVersion: nil)
        XCTAssertEqual(PcFixture.detail(never)?.status.line, "Offline")
        XCTAssertEqual(PcFixture.detail(never)?.status.detail, "Satellite 2.1.11 · 192.168.1.24")
    }

    func testAPCThatRevokedItsKeyNeedsPairing() throws {
        let detail = try XCTUnwrap(PcFixture.detail(PcFixture.pc(state: .needsPairing, protocolVersion: nil)))
        XCTAssertEqual(detail.status.line, "Needs pairing")
        XCTAssertEqual(detail.status.mark, .dot(DishTheme.warning))
    }

    func testCarryingListsEachBoundControllerOnItsSlot() throws {
        let detail = try XCTUnwrap(PcFixture.detail(PcFixture.pc()))
        XCTAssertEqual(detail.carrying.title, "Carrying · 2 of 16")
        XCTAssertEqual(detail.carrying.rows, [
            CarriedControllerState(
                id: "pad",
                name: "DualSense",
                slot: "Slot 1",
                editPage: .editBinding(controllerId: "pad", preselectedPcId: nil)
            ),
            CarriedControllerState(
                id: onScreenSlotId,
                name: "On-screen gamepad",
                slot: "Slot 2",
                editPage: .editBinding(controllerId: onScreenSlotId, preselectedPcId: nil)
            )
        ])
        XCTAssertNil(detail.carrying.empty)
        XCTAssertNil(detail.carrying.bindTitle, "all controllers are already bound to this PC")
        XCTAssertEqual(detail.carrying.slotMeter?.maxSlots, 16)
        XCTAssertEqual(detail.carrying.slotMeter?.usedByYou, 2)
        XCTAssertEqual(detail.carrying.slotMeter?.usedElsewhere, 0)
    }

    func testCarryingOffersBindAControllerTargetingThisPCAndLiveTelemetry() throws {
        let empty = try XCTUnwrap(PcFixture.detail(PcFixture.pc(bound: [])))
        XCTAssertEqual(empty.carrying.title, "Carrying · 0 of 16")
        XCTAssertEqual(empty.carrying.rows, [])
        XCTAssertEqual(empty.carrying.empty, "Nothing bound yet")
        XCTAssertEqual(empty.carrying.bindTitle, "Bind a controller")
        XCTAssertEqual(empty.carrying.bindCandidates.map(\.page), [
            .editBinding(controllerId: "pad", preselectedPcId: "lr"),
            .editBinding(controllerId: onScreenSlotId, preselectedPcId: "lr")
        ])

        let gone = try XCTUnwrap(PcFixture.detail(PcFixture.pc(bound: ["ghost"]), controllers: []))
        XCTAssertEqual(gone.carrying.rows, [
            CarriedControllerState(
                id: "ghost",
                name: "Controller",
                slot: "Slot 1",
                editPage: .editBinding(controllerId: "ghost", preselectedPcId: nil)
            )
        ])

        let liveHost = HostDiagnostics(
            summary: ConnectionSummary(id: "lr", name: "Living Room PC", address: "192.168.1.24", udpPort: 9876, live: .connected),
            facts: HostSessionFacts(
                id: "lr",
                live: true,
                offeredProtocol: 5,
                settledProtocol: 5,
                compat: .current,
                appliedEpoch: 1,
                hostEpoch: 1,
                hostBitmap: 1,
                confirmedBitmap: 1,
                backendAvailable: true,
                activeControllers: 1,
                missedAcks: 0,
                latency: LatencySummary(p50RttMs: 4.0, p99RttMs: 8.0, samples: 10, capacity: 60)
            ),
            counters: SessionCounters(sent: 100, received: 99, dropped: 1, replayGuard: 99)
        )
        let telemetry = try XCTUnwrap(pcLiveTelemetryState(host: liveHost, backendName: "hidmaestro"))
        XCTAssertEqual(telemetry.title, "Telemetry")
        XCTAssertEqual(telemetry.rows.map(\.id), ["rtt", "proto", "backend", "sent", "recv", "drop"])
        XCTAssertEqual(telemetry.rows.first { $0.id == "backend" }?.value, "hidmaestro")
    }

    func testLiveTelemetryVirtualControllersRowMatchesBackendAvailability() throws {
        func host(caps: Bool?, ack: Bool?, active: Int?) -> HostDiagnostics {
            HostDiagnostics(
                summary: ConnectionSummary(id: "lr", name: "Living Room PC", address: "192.168.1.24", udpPort: 9876, live: .connected),
                facts: HostSessionFacts(
                    id: "lr",
                    live: true,
                    offeredProtocol: 5,
                    settledProtocol: 5,
                    compat: .current,
                    appliedEpoch: 1,
                    hostEpoch: 1,
                    hostBitmap: 0,
                    confirmedBitmap: 0,
                    backendAvailable: ack,
                    activeControllers: active,
                    capabilitiesBackendAvailable: caps,
                    missedAcks: 0,
                    latency: LatencySummary(p50RttMs: 4.0, p99RttMs: 8.0, samples: 10, capacity: 60)
                ),
                counters: SessionCounters(sent: 10, received: 10, dropped: 0, replayGuard: 10)
            )
        }
        func backendValue(caps: Bool?, ack: Bool?, active: Int?, name: String?) throws -> String? {
            let state = try XCTUnwrap(pcLiveTelemetryState(host: host(caps: caps, ack: ack, active: active), backendName: name))
            return state.rows.first { $0.id == "backend" }?.value
        }

        XCTAssertEqual(try backendValue(caps: true, ack: false, active: 0, name: "hidmaestro"), "hidmaestro")
        XCTAssertEqual(try backendValue(caps: true, ack: true, active: 1, name: "hidmaestro"), "hidmaestro")
        XCTAssertEqual(try backendValue(caps: false, ack: false, active: 0, name: nil), "unavailable")
        XCTAssertEqual(try backendValue(caps: false, ack: nil, active: nil, name: nil), "unavailable")
        XCTAssertEqual(try backendValue(caps: true, ack: false, active: 1, name: "hidmaestro"), "hidmaestro · unavailable")
        XCTAssertNil(try backendValue(caps: nil, ack: false, active: 0, name: nil))
        XCTAssertEqual(try backendValue(caps: nil, ack: false, active: 1, name: nil), "unavailable")
    }

    func testWhatCarriesFollowsTheSatellitesCapabilities() throws {
        let both = try XCTUnwrap(PcFixture.detail(PcFixture.pc())?.carries)
        XCTAssertEqual(both.title, "What carries")
        XCTAssertEqual(both.sends.title, "Sends to PC")
        XCTAssertEqual(both.getsBack.title, "Gets back")
        XCTAssertEqual(PcFixture.carried(both.sends), ["Buttons, sticks", "Motion", "Touchpad", "Battery"])
        XCTAssertEqual(PcFixture.carried(both.getsBack), ["Rumble", "Trigger effects", "Light bar"])
        let neither = try XCTUnwrap(PcFixture.detail(PcFixture.pc(features: SatelliteFeaturesFact(motion: false, rumble: false)))?.carries)
        XCTAssertEqual(PcFixture.carried(neither.sends), ["Buttons, sticks", "Touchpad", "Battery"])
        XCTAssertEqual(PcFixture.carried(neither.getsBack), [])
        XCTAssertEqual(neither.getsBack.rows.map(\.title), ["Rumble", "Trigger effects", "Light bar", "Speaker"])
    }

    func testTheActionsFollowTheLink() {
        XCTAssertEqual(PcFixture.detail(PcFixture.pc())?.actions, [
            PcActionState(action: .editAddress, title: "Edit address"),
            PcActionState(action: .copyAddress, title: "Copy address"),
            PcActionState(action: .repair, title: "Re-pair"),
            PcActionState(action: .disconnect, title: "Disconnect")
        ])
        XCTAssertEqual(PcFixture.detail(PcFixture.pc(state: .unsteady(latencyMs: 40, controllers: 2)))?.actions, [
            PcActionState(action: .editAddress, title: "Edit address"),
            PcActionState(action: .copyAddress, title: "Copy address"),
            PcActionState(action: .repair, title: "Re-pair"),
            PcActionState(action: .reconnect, title: "Reconnect")
        ])
        XCTAssertEqual(PcFixture.detail(PcFixture.pc(state: .connecting))?.actions, [
            PcActionState(action: .editAddress, title: "Edit address"),
            PcActionState(action: .copyAddress, title: "Copy address"),
            PcActionState(action: .repair, title: "Re-pair"),
            PcActionState(action: .cancel, title: "Cancel")
        ])
        XCTAssertEqual(PcFixture.detail(PcFixture.pc(state: .offline(lastSeen: nil)))?.actions, [
            PcActionState(action: .editAddress, title: "Edit address"),
            PcActionState(action: .copyAddress, title: "Copy address"),
            PcActionState(action: .repair, title: "Re-pair"),
            PcActionState(action: .connect, title: "Connect")
        ])
        XCTAssertEqual(PcFixture.detail(PcFixture.pc(state: .needsPairing))?.actions, [
            PcActionState(action: .editAddress, title: "Edit address"),
            PcActionState(action: .copyAddress, title: "Copy address"),
            PcActionState(action: .repair, title: "Re-pair")
        ])
    }

    /// The card words each step of the link: being reached for with the
    /// spinner, stopped responding in the error colour, and why the last
    /// attempt failed, in the error colour, over the state.
    func testTheCardWordsAReachAFalterAndAFailure() throws {
        let reaching = try XCTUnwrap(PcFixture.detail(PcFixture.pc(state: .connecting)))
        XCTAssertEqual(reaching.status.line, "Connecting…")
        XCTAssertEqual(reaching.status.mark, .busy)
        XCTAssertEqual(reaching.status.lineColor, DishTheme.muted)
        let faltering = try XCTUnwrap(PcFixture.detail(PcFixture.pc(state: .unsteady(latencyMs: 40, controllers: 2))))
        XCTAssertEqual(faltering.status.line, "Stopped responding")
        XCTAssertEqual(faltering.status.mark, .dot(DishTheme.error))
        let failed = ConnectionFact(
            id: "lr",
            name: "Living Room PC",
            address: "192.168.1.24",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            notice: .unreachable(detail: "timed out")
        )
        let detail = try XCTUnwrap(PcFixture.detail(failed))
        XCTAssertEqual(detail.status.line, "Couldn’t reach Living Room PC. Make sure it’s on and on your network.")
        XCTAssertEqual(detail.status.lineColor, DishTheme.error)
        XCTAssertEqual(detail.status.mark, .dot(DishTheme.error))
        XCTAssertEqual(detail.actions.map(\.action), [.editAddress, .copyAddress, .repair, .connect], "Connect tries again")
    }

    func testForgetAsksFirstAndNamesWhatStops() throws {
        let detail = try XCTUnwrap(PcFixture.detail(PcFixture.pc()))
        XCTAssertEqual(detail.forget, ForgetPcState(
            button: "Forget This PC",
            title: "Forget This PC",
            message: "Its pairing key is deleted. 2 controllers stop streaming, and you’ll need the PIN again.",
            confirm: "Forget",
            cancel: "Cancel"
        ))
        XCTAssertEqual(
            PcFixture.detail(PcFixture.pc(bound: ["pad"]))?.forget.message,
            "Its pairing key is deleted. 1 controller stops streaming, and you’ll need the PIN again."
        )
        XCTAssertEqual(PcFixture.detail(PcFixture.pc(bound: []))?.forget.message, "Its pairing key is deleted. You’ll need the PIN again.")
    }

    func testANamelessPCIsTitledByItsAddress() {
        XCTAssertEqual(PcFixture.page(PcFixture.pc(name: "")).title, "192.168.1.24")
    }

    func testAPCThatWasForgottenIsGoneUnderTheGenericTitle() {
        let page = pcDetailPageState(facts: FactsFixture.shell(), id: "lr")
        XCTAssertEqual(page.title, "PC")
        XCTAssertEqual(page.content, .gone(message: "This PC is no longer remembered."))
    }

    func testAMoonlightHostUsesSingularMoonlightHostDetailAndFourSlotCapacity() throws {
        let host = ConnectionFact(
            id: "moonlight:192.168.1.40",
            name: "Apollo PC",
            address: "192.168.1.40",
            kind: .moonlight,
            state: .online(latencyMs: 6, controllers: 1),
            boundControllerIds: ["pad"]
        )
        let page = PcFixture.page(host)
        XCTAssertEqual(page.title, "Apollo PC")
        let detail = try XCTUnwrap(PcFixture.detail(host))
        XCTAssertEqual(detail.status.symbol, "desktopcomputer")
        XCTAssertEqual(detail.status.detail, "Moonlight host · 192.168.1.40")
        XCTAssertEqual(detail.carrying.title, "Carrying · 1 of 4")
        XCTAssertEqual(detail.carrying.slotMeter?.maxSlots, 4)
        XCTAssertNil(detail.carries)
        XCTAssertEqual(detail.actions.map(\.action), [.editAddress, .copyAddress, .repair, .disconnect])

        let fullHost = ConnectionFact(
            id: "moonlight:192.168.1.40",
            name: "Apollo PC",
            address: "192.168.1.40",
            kind: .moonlight,
            state: .online(latencyMs: 6, controllers: 4),
            boundControllerIds: ["p1", "p2", "p3", "p4"]
        )
        let fullDetail = try XCTUnwrap(PcFixture.detail(fullHost))
        XCTAssertNil(fullDetail.carrying.bindTitle, "full 4-of-4 Moonlight host hides Bind a controller")
        XCTAssertTrue(fullDetail.carrying.bindCandidates.isEmpty)
        XCTAssertNil(fullDetail.screenAndSound, "Moonlight hosts never show Screen and sound")
    }
}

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
            screen: ScreenPlayFacts(pcs: [makeCastScreenFact(for: pc)]),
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
