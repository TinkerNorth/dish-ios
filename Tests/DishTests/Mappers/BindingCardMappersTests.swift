// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import XCTest
@testable import Dish

final class BindingCardMappersTests: XCTestCase {

    private func satellite(
        id: String = "den",
        name: String = "Den PC",
        state: ConnectionState = .online(latencyMs: 4, controllers: 1),
        bound: [String] = ["ds"],
        maxControllers: Int = 16,
        otherSlots: Int = 0,
        notice: ConnectionFailure? = nil,
        mouseDenyReason: String? = nil
    ) -> ConnectionFact {
        ConnectionFact(
            id: id,
            name: name,
            address: "192.168.1.24",
            kind: .satellite,
            state: state,
            notice: notice,
            boundControllerIds: bound,
            maxControllers: maxControllers,
            otherSlots: otherSlots,
            mouseControlDenyReason: mouseDenyReason
        )
    }

    private func pad(
        id: String = "ds",
        name: String = "DualSense",
        link: ControllerLink = .usbC,
        battery: Int? = 84,
        connected: Bool = true,
        supported: Bool = true,
        destination: DestinationFact? = DestinationFact(id: "den", name: "Den PC", health: .online),
        emulateAs: EmulatedPad = .dualSense,
        motion: MotionFact = MotionFact(carries: true, status: nil),
        surfaces: [PlayScreen] = []
    ) -> ControllerFact {
        ControllerFact(
            id: id,
            name: name,
            link: link,
            batteryPercent: battery,
            connected: connected,
            destination: destination,
            family: .dualSense,
            emulateAs: emulateAs,
            features: [
                ControllerFeatureFact(feature: .motion, enabled: true),
                ControllerFeatureFact(feature: .rumble, enabled: true)
            ],
            supported: supported,
            motion: motion,
            surfaces: surfaces
        )
    }

    func testUnboundControllerProducesNoBindingCard() {
        XCTAssertNil(bindingCardState(pad(destination: nil)))
    }

    func testCompletingOrCancellingAnApplyDoesNotCreateABinding() {
        let unbound = pad(destination: nil)
        let ended: [ApplyProgress] = [.idle, .done, .failed(.cancelled)]
        for progress in ended {
            let apply = ApplyFact(slotId: unbound.id, connectionId: "den", progress: progress)
            XCTAssertNil(bindingCardState(unbound, apply: apply))
        }
    }

    func testCancelledChangesKeepTheRestoredRouteLive() throws {
        let original = pad()
        let restored = try XCTUnwrap(bindingCardState(original))
        for pcId in ["den", "office"] {
            let cancelled = ApplyFact(slotId: original.id, connectionId: pcId, progress: .failed(.cancelled))
            XCTAssertEqual(bindingCardState(original, apply: cancelled), restored)
        }
        let failed = ApplyFact(slotId: original.id, connectionId: "office", progress: .failed(.rejected))
        XCTAssertEqual(bindingCardState(original, apply: failed), restored)
    }

    func testPendingAndRefusedBindingsStillHaveACard() throws {
        let controller = pad(destination: nil)
        let pending = ApplyFact(slotId: controller.id, connectionId: "den", progress: .running(.binding))
        let rejected = ApplyFact(slotId: controller.id, connectionId: "den", progress: .failed(.rejected))
        let checking = try XCTUnwrap(bindingCardState(controller, apply: pending))
        XCTAssertEqual(checking.mark, .busy)
        let retry = try XCTUnwrap(bindingCardState(controller, apply: rejected))
        XCTAssertEqual(retry.editPage, .editBinding(controllerId: controller.id, preselectedPcId: "den"))
        XCTAssertEqual(retry.actions.actions.first?.action, .tryAgain(slotId: controller.id, connectionId: "den"))
    }

    func testLiveSatelliteBindingShowsRouteAndFourFactsWithContextCommands() throws {
        let controller = pad()
        let pc = satellite(bound: ["ds"])
        let reading = PadDiagnostics(controller: controller, rates: PadRates(reportHz: 500, motionHz: 250), reports: 100, wire: nil)
        let card = try XCTUnwrap(bindingCardState(controller, paired: [pc], pads: [reading]))

        XCTAssertEqual(card.name, "DualSense")
        XCTAssertEqual(card.destinationName, "Den PC")
        XCTAssertEqual(card.battery, "84%")
        XCTAssertEqual(card.mark, .dot(DishTheme.success))
        XCTAssertEqual(card.statusText, "Streaming")
        XCTAssertEqual(card.emulateLabel, "Emulate as")
        XCTAssertEqual(card.emulateValue, "DualSense")
        XCTAssertEqual(card.slotLabel, "Slot")
        XCTAssertEqual(card.slotValue, "1 of 16")
        XCTAssertEqual(card.features.sent.items.map(\.id), ["gamepad", "motion"])
        XCTAssertEqual(card.features.received.items.map(\.id), ["rumble"])
        XCTAssertTrue(card.features.sent.spoken.contains("Den PC"))
        XCTAssertEqual(card.ratesLabel, "Rates")
        XCTAssertEqual(card.ratesValue, "500 Hz · 250 Hz · 4 ms")
        XCTAssertTrue(card.isLiveStreaming)
        XCTAssertEqual(card.editTitle, "Edit binding")
        XCTAssertEqual(card.editPage, .editBinding(controllerId: "ds", preselectedPcId: nil))
        XCTAssertEqual(card.actions.open.map(\.title), ["Open"])
        XCTAssertEqual(card.actions.actions.map(\.title), ["Edit binding"])
        XCTAssertEqual(card.actions.destructive.map(\.title), ["Unbind"])
        XCTAssertTrue(card.unbind.isStreaming)
    }

    func testPlayActionsRemainInTheMenuAndTheFaceOpensTheEditor() throws {
        let pc = satellite(bound: [onScreenSlotId, "xbox"])
        let onScreen = pad(
            id: onScreenSlotId,
            name: "",
            link: .onScreen,
            battery: nil,
            destination: DestinationFact(id: "den", name: "Den PC", health: .online)
        )
        let onScreenCard = try XCTUnwrap(bindingCardState(onScreen, paired: [pc]))
        XCTAssertEqual(onScreenCard.name, "On-screen controller")
        XCTAssertEqual(onScreenCard.actions.actions.first?.title, "Open gamepad")
        XCTAssertEqual(onScreenCard.actions.actions.first?.action, .openGamepad)

        let lent = pad(
            id: "xbox",
            name: "Xbox Wireless Controller",
            link: .bluetooth,
            destination: DestinationFact(id: "den", name: "Den PC", health: .online),
            surfaces: [.touchpad]
        )
        let lentCard = try XCTUnwrap(bindingCardState(lent, paired: [pc]))
        XCTAssertEqual(lentCard.actions.actions.first?.title, "Open touchpad")
        XCTAssertEqual(lentCard.actions.actions.first?.action, .openTouchpad(slotId: "xbox"))
    }

    func testWorstFirstStatusesCoverErrorsPairingReconnectAndFullSlot() throws {
        let cantRead = try XCTUnwrap(bindingCardState(pad(supported: false)))
        XCTAssertEqual(cantRead.mark, .cross(DishTheme.error))
        XCTAssertEqual(cantRead.statusText, "Can’t be read")
        XCTAssertEqual(cantRead.ratesValue, "Paused")

        let failedApply = try XCTUnwrap(bindingCardState(
            pad(),
            apply: ApplyFact(slotId: "ds", connectionId: "den", progress: .failed(.rejected))
        ))
        XCTAssertEqual(failedApply.mark, .cross(DishTheme.error))
        XCTAssertEqual(failedApply.statusText, "Couldn’t apply")
        XCTAssertEqual(failedApply.actions.actions.first?.title, "Try again")
        XCTAssertEqual(failedApply.actions.actions.first?.action, .tryAgain(slotId: "ds", connectionId: "den"))

        let needsPairPc = satellite(state: .needsPairing, bound: [])
        let needsPair = try XCTUnwrap(bindingCardState(pad(), paired: [needsPairPc]))
        XCTAssertEqual(needsPair.mark, .triangle(DishTheme.warning))
        XCTAssertEqual(needsPair.statusText, "Needs pairing")
        XCTAssertEqual(needsPair.actions.actions.first?.title, "Pair")
        XCTAssertEqual(needsPair.actions.actions.first?.action, .pair(serverId: "den"))

        let unsteadyPc = satellite(state: .unsteady(latencyMs: 50, controllers: 1), bound: ["ds"])
        let stopped = try XCTUnwrap(bindingCardState(
            pad(destination: DestinationFact(id: "den", name: "Den PC", health: .lost)),
            paired: [unsteadyPc]
        ))
        XCTAssertEqual(stopped.mark, .triangle(DishTheme.warning))
        XCTAssertEqual(stopped.statusText, "Stopped responding")
        XCTAssertEqual(stopped.actions.actions.first?.title, "Reconnect")
        XCTAssertEqual(stopped.actions.actions.first?.action, .reconnect(connectionId: "den"))

        let fullPc = satellite(bound: ["p1", "p2"], maxControllers: 4, otherSlots: 2)
        let full = try XCTUnwrap(bindingCardState(pad(id: "ds"), paired: [fullPc]))
        XCTAssertEqual(full.mark, .triangle(DishTheme.warning))
        XCTAssertEqual(full.statusText, "No free slot")
        XCTAssertEqual(full.slotValue, "PC full · 4 of 4")
        XCTAssertEqual(full.actions.actions.first?.title, "Bind elsewhere")
    }

    func testWorstFirstStatusesCoverFeatureProblemsCheckingAndWaiting() throws {
        let motionBroken = MotionFact(carries: true, status: MotionBackendStatus(sinkSupportedForType: true, backendOk: false))
        let oneProblem = try XCTUnwrap(bindingCardState(pad(motion: motionBroken), paired: [satellite()]))
        XCTAssertEqual(oneProblem.statusText, "Motion stopped")

        let twoProblems = try XCTUnwrap(bindingCardState(
            pad(motion: motionBroken),
            paired: [satellite(mouseDenyReason: ProtocolConstants.hostDenyDisabledByHost)]
        ))
        XCTAssertEqual(twoProblems.statusText, "2 problems")

        let checking = try XCTUnwrap(bindingCardState(
            pad(destination: DestinationFact(id: "den", name: "Den PC", health: .connecting)),
            paired: [satellite()]
        ))
        XCTAssertEqual(checking.mark, .busy)
        XCTAssertEqual(checking.statusText, "Checking…")

        let offlinePad = try XCTUnwrap(bindingCardState(pad(connected: false), paired: [satellite()]))
        XCTAssertEqual(offlinePad.mark, .ring(DishTheme.muted))
        XCTAssertEqual(offlinePad.statusText, "Waiting for controller")
        XCTAssertEqual(offlinePad.slotValue, "Waiting")
        XCTAssertEqual(offlinePad.ratesValue, "Paused")
        XCTAssertTrue(offlinePad.features.sent.items.isEmpty)
        XCTAssertTrue(offlinePad.features.received.items.isEmpty)
        XCTAssertEqual(offlinePad.detailColor, DishTheme.muted)

        let waitingPc = try XCTUnwrap(bindingCardState(
            pad(destination: DestinationFact(id: "den", name: "Den PC", health: .lost)),
            paired: [satellite(state: .offline(lastSeen: nil), bound: [])]
        ))
        XCTAssertEqual(waitingPc.mark, .ring(DishTheme.muted))
        XCTAssertEqual(waitingPc.statusText, "Waiting for PC")
    }

    func testEmptyBindingCardAndLiveRatesFormatter() {
        let empty = emptyBindingCardState()
        XCTAssertEqual(empty.title, "No active bindings")
        XCTAssertEqual(empty.body, "Connect a controller to a PC to start playing.")
        XCTAssertEqual(empty.addTitle, "Add a binding")

        let rates = PadRates(reportHz: 500, motionHz: 120, touchHz: 60)
        let screen = bindingRates(.onScreen, rates, latencyMs: 4)
        XCTAssertEqual(screen.text, "120 Hz · 60 Hz · 4 ms")
        XCTAssertEqual(screen.items.compactMap(\.symbol), ["gyroscope", "hand.point.up.left"])
        XCTAssertEqual(screen.spoken, "Motion rate 120 Hz, Touch 60 Hz, Round trip 4 ms")
        let physical = bindingRates(.physicalMotion, rates, latencyMs: 4)
        XCTAssertEqual(physical.items.compactMap(\.symbol), ["gamecontroller.fill", "gyroscope"])
        XCTAssertEqual(physical.spoken, "Input rate 500 Hz, Motion rate 120 Hz, Round trip 4 ms")
        XCTAssertEqual(bindingRates(.input, rates, latencyMs: nil).text, "500 Hz")
        XCTAssertEqual(bindingRates(.physicalMotion, nil, latencyMs: 4).text, "4 ms")
        XCTAssertEqual(bindingRates(.input, nil, latencyMs: nil).text, "–")
    }

    func testOnlyActiveFeaturesShowAndMouseBelongsToThePC() throws {
        let pc = satellite(bound: [onScreenSlotId])
        let screen = pad(id: onScreenSlotId, link: .onScreen)
        let off = ForwardingFlags(motion: false, rumble: false)
        let card = try XCTUnwrap(bindingCardState(screen, paired: [pc], forwarding: off))
        XCTAssertEqual(card.features.sent.items.map(\.id), ["gamepad", "touchpad"])
        XCTAssertTrue(card.features.received.items.isEmpty)
        let stopped = MotionFact(carries: true, status: MotionBackendStatus(sinkSupportedForType: true, backendOk: false))
        let broken = try XCTUnwrap(bindingCardState(pad(motion: stopped, surfaces: [.mouse]), paired: [satellite()]))
        XCTAssertEqual(broken.features.sent.items.map(\.id), ["gamepad"])
    }

    func testMoonlightBindingCardFormatsAutoAndExplicitHostControllerTypes() throws {
        let host = ConnectionFact(
            id: "moonlight:192.168.1.40",
            name: "Apollo PC",
            address: "192.168.1.40",
            kind: .moonlight,
            state: .online(latencyMs: 6, controllers: 1),
            boundControllerIds: ["ds"]
        )
        let cases: [(UInt8, Bool, String)] = [
            (MoonlightControllerType.auto, false, "Auto"),
            (MoonlightControllerType.xbox, true, "Xbox"),
            (MoonlightControllerType.playStation, false, "PlayStation"),
            (MoonlightControllerType.nintendo, true, "Nintendo")
        ]
        for (rawType, isOverride, expected) in cases {
            let controller = ControllerFact(
                id: "ds",
                name: "DualSense",
                link: .usbC,
                batteryPercent: 80,
                destination: DestinationFact(id: host.id, name: host.name, health: .online),
                family: .dualSense,
                emulateAs: .dualSense,
                hostEmulation: HostEmulationFact(type: Int(rawType), isOverride: isOverride)
            )
            let card = try XCTUnwrap(bindingCardState(controller, paired: [host]))
            XCTAssertEqual(card.emulateValue, expected)
            XCTAssertEqual(card.slotValue, "1 of 4")
        }
    }
}
