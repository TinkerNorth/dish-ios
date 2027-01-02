// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// A container whose on-screen controller routes to a recorder, with the loop's
/// ticker and the motion sensor in the test's hands.
@MainActor
private struct PlayModel {
    let container: AppContainer
    let source = FakeControllerSource()
    let recorder = InputRecorder()
    let ticker = ManualTicker()
    let batteryTicker = ManualTicker()
    let sensor: FakeMotionSensor

    init(
        _ test: XCTestCase,
        sensor: FakeMotionSensor = FakeMotionSensor(),
        pads: [ControllerSlot] = [],
        deviceBattery: any DeviceBattery = InertDeviceBattery()
    ) throws {
        self.sensor = sensor
        source.slots = pads
        var seams = AppContainerSeams()
        seams.deviceBattery = deviceBattery
        seams.batteryTicker = batteryTicker
        container = try makeIsolatedContainer(
            defaults: TestDefaults.fresh(test),
            controllerSource: source,
            motionSensor: sensor,
            resendTicker: ticker,
            seams: seams
        )
        source.processor.route(recorder.route)
    }

    var play: PlayFacts? {
        container.shellFacts.play
    }

    var onScreenController: ControllerFact? {
        container.shellFacts.controllers.first { $0.id == onScreenSlotId }
    }

    /// The controller page's Emulate as. The pick republishes the routes from
    /// the bindings, so the recorder is put back as the unbound pad's sink.
    func emulate(_ pad: EmulatedPad) {
        container.controllersStore.setEmulatedType(slotId: onScreenSlotId, pad)
        source.processor.route(recorder.route)
    }

    /// One of the controller page's switches, with the recorder put back likewise.
    func flip(_ feature: SlotSwitch, _ on: Bool) {
        container.controllersStore.setControllerFeature(slotId: onScreenSlotId, feature, enabled: on)
        source.processor.route(recorder.route)
    }
}

/// The play intents: the screens open and close on the on-screen
/// controller's slot, or lend the phone's touchpad and mouse to a pad the
/// phone is aimed at; the pause menu's switches are the on-screen slot's
/// own; and Stop gamepad closes the screen and nothing more, the on-screen
/// controller being always listed.
@MainActor
final class PlaySurfaceCoordinatorTests: XCTestCase {

    func testTheOnScreenControllerIsListedBeforeAnyScreenOpens() throws {
        let played = try PlayModel(self)
        XCTAssertNil(played.play)
        let controller = try XCTUnwrap(played.onScreenController, "always one of the controllers, as Android's Virtual Controller is")
        XCTAssertNil(controller.destination)
    }

    func testOpeningTheGamepadShowsItAndListsTheOnScreenController() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        XCTAssertEqual(played.play?.screen, .gamepad)
        let controller = try XCTUnwrap(played.onScreenController)
        XCTAssertEqual(controller.link, .onScreen)
        XCTAssertNil(controller.batteryPercent)
        XCTAssertEqual(controller.features.map(\.feature), [.motion, .rumble])
        XCTAssertTrue(played.ticker.running, "the resend loop runs while a screen is up")
    }

    func testEachScreenOpensByItsOwnIntentAndByTheDispatcher() throws {
        let played = try PlayModel(self)
        played.container.openTouchpad()
        XCTAssertEqual(played.play?.screen, .touchpad)
        played.container.openMouse()
        XCTAssertEqual(played.play?.screen, .mouse)
        for screen in PlayScreen.allCases {
            played.container.playStore.openPlay(screen)
            XCTAssertEqual(played.play?.screen, screen)
        }
    }

    func testATouchOnTheGamepadReachesTheOnScreenSlotsRoute() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        played.container.playStore.onScreenPad(.press(.faceB))
        XCTAssertEqual(played.recorder.reports.map(\.id), [onScreenSlotId])
        XCTAssertEqual(played.recorder.reports.last?.report.buttons, WireButton.faceB.bit)
    }

    func testTheOnScreenControllerSendsWithoutDeadZones() throws {
        let played = try PlayModel(self)
        played.container.playStore.onScreenPad(.stick(.left, x: 0.02, y: 0))
        XCTAssertEqual(played.recorder.reports.last?.report.lx, 655)
    }

    func testTheMouseSendsTouchesThroughTheSamePath() throws {
        let played = try PlayModel(self)
        played.container.openMouse()
        played.container.playStore.onScreenTouch(.rightButton(held: true))
        XCTAssertEqual(played.recorder.touches.last?.sample.rightPressed, true)
    }

    func testClosingReleasesWhatTheScreenHeldAndDropsTheScreen() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        played.container.playStore.onScreenPad(.press(.faceA))
        played.container.playStore.closePlay()
        XCTAssertNil(played.play)
        XCTAssertEqual(played.recorder.reports.last?.report, .released)
        XCTAssertNotNil(played.onScreenController, "closing keeps the controller listed")
    }

    func testClosingWithNoScreenUpDoesNothing() throws {
        let played = try PlayModel(self)
        played.container.playStore.closePlay()
        XCTAssertEqual(played.recorder.sent, [])
    }

    func testMovingToAnotherScreenReleasesWhatTheGamepadHeld() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        played.container.playStore.onScreenPad(.press(.faceA))
        played.container.openTouchpad()
        XCTAssertEqual(played.recorder.reports.last?.report, .released)
        XCTAssertEqual(played.play?.screen, .touchpad)
        XCTAssertTrue(played.ticker.running)
    }

    func testRumbleAndMotionAreTheOnScreenSlotsOwnSwitches() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        played.flip(.rumble, false)
        played.flip(.motion, false)
        XCTAssertEqual(played.play?.rumble, false)
        XCTAssertEqual(played.play?.motion, false)
        XCTAssertFalse(played.container.forwardingFlags(slotId: onScreenSlotId).rumble, "the return path gates on it")
        let features = try XCTUnwrap(played.onScreenController?.features)
        XCTAssertEqual(features.map(\.enabled), [false, false])
    }

    func testEmulateAsPicksThePadThePCSeesAndAnXboxPadHasNoMotion() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        XCTAssertEqual(played.play?.emulateAs, .xboxWireless)
        XCTAssertEqual(played.play?.motionAvailability, .padHasNone)
        played.emulate(.dualSense)
        XCTAssertEqual(played.play?.emulateAs, .dualSense)
        XCTAssertEqual(played.onScreenController?.emulateAs, .dualSense)
        XCTAssertEqual(played.play?.motionAvailability, .available)
    }

    func testAPhoneWithoutMotionSensorsSaysSoAndOffersNoMotionSwitch() throws {
        let played = try PlayModel(self, sensor: FakeMotionSensor(available: false))
        played.emulate(.dualSense)
        played.container.openGamepad()
        XCTAssertEqual(played.play?.motionAvailability, .phoneHasNone)
        XCTAssertEqual(played.onScreenController?.features.map(\.feature), [.rumble])
    }

    /// The pad's type and its Motion switch are on the controller's page,
    /// which the play cover hides: the gamepad reads both as it opens.
    func testMotionRunsOnTheGamepadWhileItsSwitchIsOnAndThePadCarriesIt() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        XCTAssertFalse(played.sensor.running, "an Xbox pad has no motion")
        played.container.playStore.closePlay()
        played.emulate(.dualSense)
        played.container.openGamepad()
        XCTAssertTrue(played.sensor.running)
        played.sensor.feed(phoneAtRestTopLeft)
        XCTAssertEqual(played.recorder.motion.map(\.id), [onScreenSlotId])
        played.container.openMouse()
        XCTAssertFalse(played.sensor.running, "the mouse carries no motion")
        played.container.openGamepad()
        XCTAssertTrue(played.sensor.running)
        played.container.playStore.closePlay()
        XCTAssertFalse(played.sensor.running)
        played.flip(.motion, false)
        played.container.openGamepad()
        XCTAssertFalse(played.sensor.running, "its switch is off")
    }

    func testASwitchProMakesTheRailsDigital() throws {
        let played = try PlayModel(self)
        played.emulate(.switchPro)
        played.container.openGamepad()
        played.container.playStore.onScreenPad(.trigger(.right, railY: 0.9))
        XCTAssertEqual(played.recorder.reports.last?.report.rt, 255)
    }

    func testADualSenseEdgeKeepsTheRailsAnalog() throws {
        let played = try PlayModel(self)
        played.emulate(.dualSenseEdge)
        played.container.openGamepad()
        played.container.playStore.onScreenPad(.trigger(.right, railY: 0.625))
        XCTAssertEqual(played.recorder.reports.last?.report.rt, 128)
    }

    func testStopGamepadClosesTheScreenAndKeepsTheControllerListed() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        played.container.playStore.onScreenPad(.press(.faceA))
        played.container.stopOnScreenGamepad()
        XCTAssertNil(played.play)
        XCTAssertNotNil(played.onScreenController, "the screen goes, the controller stays")
        XCTAssertEqual(played.recorder.reports.last?.report, .released)
    }

    /// Aimed at a pad, the mouse and the touchpad go through that pad's
    /// slot: its feed carries the touches, its flags declare the screen, and
    /// the pause menu keeps to the two screens; closing returns the aim.
    func testAimedAtAPadTheMouseGoesThroughItsSlot() throws {
        let xbox = ControllerSlot(
            id: "xbox",
            name: "Xbox Wireless Controller",
            capabilities: ControllerCapabilities(hasRumble: true),
            family: .xbox
        )
        let played = try PlayModel(self, pads: [xbox])
        played.container.playStore.aimPlay(at: "xbox")
        played.container.openMouse()
        XCTAssertEqual(played.play?.target, .pad(id: "xbox", name: "Xbox Wireless Controller"))
        XCTAssertEqual(played.container.forwardingFlags(slotId: "xbox").phoneSurface, .mouse)
        XCTAssertNil(played.container.forwardingFlags(slotId: onScreenSlotId).phoneSurface)
        played.container.playStore.onScreenTouch(.finger(.first, x: 0.5, y: 0.5))
        XCTAssertEqual(played.recorder.touches.last?.id, "xbox")
        played.container.openTouchpad()
        XCTAssertEqual(
            played.container.forwardingFlags(slotId: "xbox").phoneSurface,
            .touchpad,
            "the pause menu moves within the pad's screens"
        )
        played.container.playStore.closePlay()
        XCTAssertNil(played.container.forwardingFlags(slotId: "xbox").phoneSurface)
        XCTAssertEqual(played.recorder.touches.last?.id, "xbox", "the release heals where the touches went")
        played.container.openGamepad()
        XCTAssertEqual(played.play?.target, .onScreen, "the gamepad is the on-screen controller's own")
    }

    /// A screen already up keeps its aim; a new aim waits for the next one.
    func testAnAimWhileAScreenIsUpWaits() throws {
        let played = try PlayModel(self)
        played.container.openMouse()
        played.container.playStore.aimPlay(at: "pad")
        XCTAssertEqual(played.play?.target, .onScreen)
    }

    func testSetupBindingTheOnScreenGamepadListsItWithTheWalksPicks() throws {
        let played = try PlayModel(self)
        played.container.controllersStore.startSetup(.input)
        played.container.controllersStore.pickSetupInput(.onScreen)
        played.container.controllersStore.answerLocalNetwork(allowed: true)
        played.container.controllersStore.pickSetupDestination(.satellite(id: "sat"))
        played.container.controllersStore.setSetupEmulateAs(.dualShock4)
        played.container.controllersStore.setSetupMotion(false)
        played.container.controllersStore.bindSetup()
        let controller = try XCTUnwrap(played.onScreenController)
        XCTAssertEqual(controller.emulateAs, .dualShock4)
        XCTAssertEqual(controller.features.first { $0.feature == .motion }?.enabled, false)
    }

    func testSetupBindingAPadLeavesTheOnScreenControllerUnbound() throws {
        let played = try PlayModel(self)
        played.container.controllersStore.startSetup(.input)
        played.container.controllersStore.pickSetupInput(.wired)
        played.container.controllersStore.answerLocalNetwork(allowed: true)
        played.container.controllersStore.pickSetupDestination(.satellite(id: "sat"))
        played.container.controllersStore.bindSetup()
        let controller = try XCTUnwrap(played.onScreenController, "always listed")
        XCTAssertNil(controller.destination, "the walk bound the pad, not the on-screen controller")
    }

    func testTheOnScreenSlotsRumbleIsGatedByItsSwitchOnTheReturnPath() throws {
        let played = try PlayModel(self)
        let actuators = RecordingActuators()
        let feedback = PadFeedback(actuators: actuators, queue: DispatchSerialQueue(label: "test.feedback"))
        played.flip(.rumble, false)
        let bound = SatellitePadKey(connectionId: "sat", controllerIndex: 0)
        let off = BoundSlotRoute(
            slotId: onScreenSlotId,
            flags: played.container.forwardingFlags(slotId: onScreenSlotId)
        )
        let routes = FeedbackRoutes(
            connectionId: "sat",
            snapshot: RoutingSnapshot(bySatellitePad: [bound: off]),
            global: ForwardingFlags(),
            feedback: feedback
        )
        routes.rumble(controllerIndex: 0, strong: 40000, weak: 0, durationMs: 100)
        played.flip(.rumble, true)
        let on = BoundSlotRoute(
            slotId: onScreenSlotId,
            flags: played.container.forwardingFlags(slotId: onScreenSlotId)
        )
        let live = FeedbackRoutes(
            connectionId: "sat",
            snapshot: RoutingSnapshot(bySatellitePad: [bound: on]),
            global: ForwardingFlags(),
            feedback: feedback
        )
        live.rumble(controllerIndex: 0, strong: 40000, weak: 0, durationMs: 100)
        feedback.queue.sync {}
        XCTAssertEqual(actuators.actuations, [.rumble(onScreenSlotId, strong: 40000, weak: 0, durationMs: 100)])
    }

    // MARK: - The device's battery

    private let deviceReading = BatteryReading(level: 64, state: .discharging)

    func testTheOnScreenControllerSendsTheDevicesBatteryOnTheSteadyCadence() throws {
        let played = try PlayModel(self, deviceBattery: FakeDeviceBattery(deviceReading))
        played.container.openGamepad()
        (1 ... 31).forEach { _ in played.batteryTicker.fire() }
        let sent = played.recorder.batteries
        XCTAssertEqual(sent.map(\.id), [onScreenSlotId, onScreenSlotId], "the steady samples at seconds 1 and 31")
        XCTAssertEqual(sent.map(\.reading), [deviceReading, deviceReading])
        XCTAssertNil(played.onScreenController?.batteryPercent, "its card has no battery of its own")
    }

    func testTheOnScreenBatteryTimerIsGatedToActivePlayOrConnectedSessions() throws {
        let played = try PlayModel(self, deviceBattery: FakeDeviceBattery(deviceReading))
        XCTAssertFalse(played.batteryTicker.running, "an idle app does not wake at 1 Hz when no session or play screen is active")
        played.container.openGamepad()
        XCTAssertTrue(played.batteryTicker.running, "opening the gamepad starts the device battery cadence")
        played.container.stopOnScreenGamepad()
        XCTAssertFalse(played.batteryTicker.running, "closing the gamepad with no live binding stops the 1 Hz timer")
    }

    func testAnIphoneWithNoBatterySendsTheOnScreenHostNothing() throws {
        let played = try PlayModel(self)
        played.container.openGamepad()
        (1 ... 31).forEach { _ in played.batteryTicker.fire() }
        XCTAssertTrue(played.recorder.batteries.isEmpty)
    }

    func testTheOnScreenControllerClaimsABatteryItsHostCanRead() throws {
        let played = try PlayModel(self)
        XCTAssertTrue(played.container.onScreenCapabilities.hasBattery)
    }

    func testDirectSurfaceCoordinatorStateFormFactorAndSyncHelpersWork() throws {
        let played = try PlayModel(self)
        let surface = played.container.coordinators.surface
        let pc = played.container.poolSatellite("surf").id

        XCTAssertFalse(surface.isPlayOpen)
        XCTAssertGreaterThan(surface.padArrange.overlayOpacity, 0)
        surface.updateClientFormFactor(isTablet: true)
        #if os(tvOS)
        XCTAssertEqual(surface.platformFamily, .tvOS)
        #else
        XCTAssertEqual(surface.platformFamily, .iPad)
        #endif
        XCTAssertNil(surface.facts.playFacts)

        surface.adoptOnScreen(SetupDraft(input: .onScreen, destination: .satellite(id: pc), emulateAs: .dualSense, motion: true))
        surface.aimMouse(at: pc)
        surface.openMouse(for: pc)
        XCTAssertTrue(surface.isPlayOpen)

        surface.syncPlaySessionPointer()
        surface.evaluatePlayLinkGuard()
        surface.syncOnScreenBattery()
        surface.reconnectPlayTarget()
        surface.closePlay()
        XCTAssertFalse(surface.isPlayOpen)
    }
}
