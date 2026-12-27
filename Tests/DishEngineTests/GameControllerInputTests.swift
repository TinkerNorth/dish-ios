// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import GameController
import XCTest
@testable import DishEngine

/// The bridge over GameController's own snapshot pad, which holds values the
/// test sets and attaches like a real one: the sample is taken in the
/// framework's orientation, a connect hands the pad its own input queue
/// before any handler, and the handlers run there, off the main thread.
@MainActor
final class GameControllerInputTests: XCTestCase {

    private func snapshotPad() throws -> (GCController, GCExtendedGamepad) {
        let controller = GCController.withExtendedGamepad()
        return try (controller, XCTUnwrap(controller.extendedGamepad))
    }

    private func input(
        connected: [GCController] = [],
        center: NotificationCenter = NotificationCenter(),
        deviceBattery: any DeviceBattery = InertDeviceBattery()
    ) -> GameControllerInput {
        GameControllerInput(connected: connected, center: center, batteryTicker: ManualTicker(), deviceBattery: deviceBattery)
    }

    private func spinUntil(_ predicate: () -> Bool, message: String) {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, !predicate() {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(predicate(), message)
    }

    func testAStickPushedUpIsSampledUpAndTheHomeButtonIsGuide() throws {
        let (_, pad) = try snapshotPad()
        pad.leftThumbstick.setValueForXAxis(-1, yAxis: 1)
        pad.rightThumbstick.setValueForXAxis(1, yAxis: -1)
        pad.buttonHome?.setValue(1)
        pad.buttonA.setValue(1)
        pad.leftTrigger.setValue(1)
        let sample = GameControllerInput.padSample(pad)
        let report = wireReport(sample)
        // tvOS reserves the Home/TV button for system Control Center so Apple's
        // snapshot extended gamepad omits `buttonHome` there; iOS exposes it.
        let expectedButtons: WireButtonWord = pad.buttonHome != nil ? [.guide, .faceA] : [.faceA]
        XCTAssertEqual(sample.pressed, expectedButtons, "the sample's word holds exactly the held buttons")
        XCTAssertEqual(report.ly, 32767, "up on the pad is up on the wire")
        XCTAssertEqual(report.ry, -32767)
        XCTAssertEqual(report.lx, -32767)
        XCTAssertEqual(report.rx, 32767)
        XCTAssertEqual(report.lt, 255)
        let expectedWire = pad.buttonHome != nil ? (WireButton.guide.bit | WireButton.faceA.bit) : WireButton.faceA.bit
        XCTAssertEqual(report.buttons, expectedWire)
    }

    func testEveryButtonOfThePadSetsItsWireBit() throws {
        let (_, pad) = try snapshotPad()
        let buttons: [(GCControllerButtonInput?, WireButton)] = [
            (pad.buttonA, .faceA), (pad.buttonB, .faceB), (pad.buttonX, .faceX), (pad.buttonY, .faceY),
            (pad.leftShoulder, .leftShoulder), (pad.rightShoulder, .rightShoulder), (pad.buttonMenu, .start), (pad.buttonOptions, .back), (
                pad.leftThumbstickButton,
                .leftThumb
            ), (pad.rightThumbstickButton, .rightThumb)
        ]
        for (input, button) in buttons {
            let held = try XCTUnwrap(input, "the snapshot pad has \(button)")
            held.setValue(1)
            XCTAssertEqual(GameControllerInput.heldButtons(pad), [button], "\(button) alone")
            held.setValue(0)
        }
        let directions: [(Float, Float, WireButton)] = [(0, 1, .dpadUp), (0, -1, .dpadDown), (-1, 0, .dpadLeft), (1, 0, .dpadRight)]
        for (x, y, button) in directions {
            pad.dpad.setValueForXAxis(x, yAxis: y)
            XCTAssertEqual(GameControllerInput.heldButtons(pad), [button], "\(button) alone")
        }
    }

    func testALaunchSweepListsThePadWithItsFamilyAndCapabilities() throws {
        XCTAssertTrue(input().slots.isEmpty, "no pad, no slot")
        let (controller, _) = try snapshotPad()
        let input = input(connected: [controller])
        let slot = try XCTUnwrap(input.slots.first)
        XCTAssertEqual(input.slots.count, 1)
        XCTAssertEqual(slot.id, input.slotId(for: controller))
        XCTAssertEqual(slot.name, controller.vendorName ?? controller.productCategory)
        XCTAssertTrue(slot.readable)
        XCTAssertEqual(slot.link, .bluetooth, "a snapshot pad is not attached to the device")
        XCTAssertFalse(slot.capabilities.hasTriggerEffects, "only a DualSense takes trigger effects")
        XCTAssertFalse(slot.capabilities.hasExtendedButtons, "only an Xbox Elite has paddles to send")
    }

    func testAConnectHandsThePadItsInputQueueAndADisconnectLetsItGo() throws {
        let center = NotificationCenter()
        let input = input(center: center)
        let (controller, pad) = try snapshotPad()
        center.post(name: .GCControllerDidConnect, object: controller)
        spinUntil({ !input.slots.isEmpty }, message: "the connect attaches the pad")
        let queue = input.handlerQueue(for: input.slotId(for: controller))
        XCTAssertTrue(controller.handlerQueue === queue)
        XCTAssertEqual(queue.label, "com.tinkernorth.dish.input.\(input.slotId(for: controller))")
        XCTAssertEqual(controller.handlerQueue.qos, .userInteractive)
        XCTAssertNotNil(pad.valueChangedHandler)
        center.post(name: .GCControllerDidDisconnect, object: controller)
        spinUntil({ input.slots.isEmpty }, message: "the disconnect detaches it")
        XCTAssertNil(pad.valueChangedHandler, "a gone pad's handler is cleared")
    }

    /// The handler is the framework's to call on the pad's queue; called
    /// here as the framework calls it, it publishes the pad whole.
    func testTheReportHandlerPublishesThePadThroughItsFeed() throws {
        let (controller, pad) = try snapshotPad()
        let input = input(connected: [controller])
        let recorder = InputRecorder()
        input.processor.route(recorder.route)
        pad.leftThumbstick.setValueForXAxis(0, yAxis: 1)
        controller.handlerQueue.sync { pad.valueChangedHandler?(pad, pad.leftThumbstick) }
        XCTAssertEqual(recorder.reports.map(\.report.ly), [32767])
    }

    /// The framework calls a pad's handler for every element that moves:
    /// replayed, the same mapped report over and over goes out once, and
    /// each change goes out once.
    func testAReplayedHandlerSequencePublishesOnlyTheChanges() throws {
        let (controller, pad) = try snapshotPad()
        let input = input(connected: [controller])
        let recorder = InputRecorder()
        input.processor.route(recorder.route)
        input.processor.setDeadzones(deviceId: input.slotId(for: controller), GamepadInputProcessor.Deadzones())
        for leftY: Float in [1, 1, 1, 0, 0, 1] {
            pad.leftThumbstick.setValueForXAxis(0, yAxis: leftY)
            controller.handlerQueue.sync { pad.valueChangedHandler?(pad, pad.leftThumbstick) }
        }
        XCTAssertEqual(recorder.reports.map(\.report.ly), [32767, 0, 32767], "three changes, three reports")
    }

    // MARK: - Paddles

    /// The snapshot pad's profile names the four paddle buttons an Elite's
    /// has, so they stand in for an Elite's own.
    private func snapshotPaddles(_ pad: GCExtendedGamepad) throws -> GameControllerInput.PaddleInputs {
        try GameControllerInput.PaddleInputs(
            one: XCTUnwrap(pad.buttons[GCInputXboxPaddleOne]),
            two: XCTUnwrap(pad.buttons[GCInputXboxPaddleTwo]),
            three: XCTUnwrap(pad.buttons[GCInputXboxPaddleThree]),
            four: XCTUnwrap(pad.buttons[GCInputXboxPaddleFour])
        )
    }

    func testAnElitesPaddlesAreSdlsPaddlesTheRightHandsFirst() throws {
        let (_, pad) = try snapshotPad()
        let paddles = try snapshotPaddles(pad)
        let bits: [(GCControllerButtonInput, UInt32)] = [
            (paddles.one, ProtocolConstants.extButtonRightPaddle1),
            (paddles.two, ProtocolConstants.extButtonRightPaddle2),
            (paddles.three, ProtocolConstants.extButtonLeftPaddle1),
            (paddles.four, ProtocolConstants.extButtonLeftPaddle2)
        ]
        XCTAssertEqual(GameControllerInput.padSample(pad, paddles: paddles).extButtons, 0, "no paddle held")
        for (paddle, bit) in bits {
            paddle.setValue(1)
            XCTAssertEqual(GameControllerInput.padSample(pad, paddles: paddles).extButtons, bit, "\(paddle) alone")
            paddle.setValue(0)
        }
        paddles.one.setValue(1)
        paddles.four.setValue(1)
        let both = GameControllerInput.padSample(pad, paddles: paddles).extButtons
        XCTAssertEqual(both, ProtocolConstants.extButtonRightPaddle1 | ProtocolConstants.extButtonLeftPaddle2, "levels, not edges")
    }

    /// SDL's mapping has GameController's own word behind it: each paddle is
    /// an alias of the back button it is, P1 and P2 the right hand's, upper
    /// first, P3 and P4 the left's.
    func testGameControllersOwnAliasesPlaceEachPaddleAsSdlDoes() throws {
        let (_, pad) = try snapshotPad()
        let paddles = try snapshotPaddles(pad)
        XCTAssertTrue(paddles.one.aliases.contains(GCButtonElementName.backRightButton(position: 0).rawValue))
        XCTAssertTrue(paddles.two.aliases.contains(GCButtonElementName.backRightButton(position: 1).rawValue))
        XCTAssertTrue(paddles.three.aliases.contains(GCButtonElementName.backLeftButton(position: 0).rawValue))
        XCTAssertTrue(paddles.four.aliases.contains(GCButtonElementName.backLeftButton(position: 1).rawValue))
    }

    func testAHeldPaddleGoesOutWithThePadsReport() throws {
        let (controller, pad) = try snapshotPad()
        let input = input(connected: [controller])
        let recorder = InputRecorder()
        input.processor.route(recorder.route)
        let paddles = try snapshotPaddles(pad)
        let feed = input.processor.feed(for: input.slotId(for: controller))
        paddles.three.setValue(1)
        controller.handlerQueue.sync { GameControllerInput.pushReport(pad: pad, paddles: paddles, feed: feed) }
        XCTAssertEqual(recorder.reports.map(\.report.extButtons), [ProtocolConstants.extButtonLeftPaddle1])
    }

    /// GameController names paddles only on its Xbox profile, and there only
    /// for a pad that has them: the Xbox Wireless pad's are nil.
    func testOnlyAnXboxProfileThatNamesItsPaddlesHasThem() throws {
        let (_, pad) = try snapshotPad()
        XCTAssertNil(GameControllerInput.paddleInputs(pad), "not an Xbox profile")
        XCTAssertNil(GameControllerInput.paddleInputs(GCXboxGamepad()), "an Xbox profile without paddles")
        XCTAssertEqual(GameControllerInput.padSample(pad).extButtons, 0)
    }

    func testEachControllerGetsAQueueOfItsOwnKeptAcrossAReattach() throws {
        let (first, _) = try snapshotPad()
        let (second, _) = try snapshotPad()
        let input = input(connected: [first, second])
        XCTAssertFalse(first.handlerQueue === second.handlerQueue, "two pads, two queues, so neither waits for the other")
        XCTAssertEqual(input.slots.count, 2, "two identical pads, two slots")
        let queue = first.handlerQueue
        input.attach(first)
        XCTAssertTrue(first.handlerQueue === queue, "a re-attach keeps the pad's queue, so its feed keeps one thread")
        XCTAssertEqual(input.slots.count, 2, "a re-attach replaces the slot, never adds one")
    }

    // MARK: - Identity and family

    func testTwoIdenticalPadsTakeTheLowestFreeOrdinal() {
        XCTAssertEqual(lowestFreeSlotId(base: "gc:x:y", taken: []), "gc:x:y")
        XCTAssertEqual(lowestFreeSlotId(base: "gc:x:y", taken: ["gc:x:y"]), "gc:x:y#1")
        XCTAssertEqual(lowestFreeSlotId(base: "gc:x:y", taken: ["gc:x:y", "gc:x:y#1"]), "gc:x:y#2")
    }

    func testTheNameInASlotIdIsItsVendorOrItsCategory() {
        XCTAssertEqual(padName(fromSlotId: "gc:Xbox Wireless Controller:Xbox One"), "Xbox Wireless Controller")
        XCTAssertEqual(padName(fromSlotId: "gc:DualSense Wireless Controller:DualSense#1"), "DualSense Wireless Controller")
        XCTAssertEqual(
            padName(fromSlotId: "gc:unknown:Nintendo Switch Online N64#2"),
            "Nintendo Switch Online N64",
            "no vendor: the category"
        )
        XCTAssertEqual(padName(fromSlotId: "pad"), "pad", "an id of another shape is its own name")
    }

    func testTheProductCategoryPicksTheFamilyAndTheFamilyItsEmulation() {
        XCTAssertEqual(padFamily(productCategory: GCProductCategoryDualSense, vendorName: nil), .dualSense)
        XCTAssertEqual(padFamily(productCategory: GCProductCategoryDualShock4, vendorName: nil), .dualShock4)
        XCTAssertEqual(padFamily(productCategory: GCProductCategoryXboxOne, vendorName: nil), .xbox)
        XCTAssertEqual(padFamily(productCategory: "Switch Pro Controller", vendorName: nil), .nintendo)
        XCTAssertEqual(padFamily(productCategory: GCProductCategoryMFi, vendorName: "Backbone One"), .other)
        XCTAssertEqual(PadFamily.nintendo.emulatedPad, .switchPro)
        XCTAssertEqual(PadFamily.other.emulatedPad, .xboxWireless)
    }

    // MARK: - Battery

    func testTheBatteryCadenceIsTheSteadySampleEveryThirtySecondsAndTheWatchBetween() {
        let polls = (0 ... 40).compactMap { second in batteryPoll(secondsSinceAttach: second).map { (second, $0) } }
        XCTAssertEqual(polls.filter { $0.1 == .steady }.map(\.0), [1, 31])
        XCTAssertEqual(polls.filter { $0.1 == .watch }.map(\.0), [4, 7, 10, 13, 16, 19, 22, 25, 28, 34, 37, 40])
    }

    func testABatteryLevelBecomesAPercentAndAnUnknownLevelNone() {
        XCTAssertEqual(batteryReading(level: 0.84, state: .charging), BatteryReading(level: 84, state: .charging))
        XCTAssertEqual(batteryReading(level: 1.2, state: .full), BatteryReading(level: 100, state: .full))
        XCTAssertEqual(batteryReading(level: -1, state: .unknown), BatteryReading(level: nil, state: .unknown))
    }

    func testTheWatchForwardsOnlyAChargeStateChangeAndTheSteadySampleAlways() throws {
        let (controller, _) = try snapshotPad()
        let input = input(connected: [controller])
        let id = input.slotId(for: controller)
        let recorder = InputRecorder()
        input.processor.route(recorder.route)
        let discharging = BatteryReading(level: 50, state: .discharging)
        input.forwardBattery(deviceId: id, pad: discharging, poll: .steady)
        input.forwardBattery(deviceId: id, pad: discharging, poll: .watch)
        input.forwardBattery(deviceId: id, pad: BatteryReading(level: 50, state: .charging), poll: .watch)
        input.forwardBattery(deviceId: id, pad: BatteryReading(level: 51, state: .charging), poll: .steady)
        XCTAssertEqual(recorder.batteries.map(\.reading.level), [50, 50, 51])
        XCTAssertEqual(input.slots.first?.battery, BatteryReading(level: 51, state: .charging), "the slot shows the last reading")
    }

    func testTheBatteryClockRunsWhileAPadIsAttached() throws {
        let ticker = ManualTicker()
        let (controller, _) = try snapshotPad()
        let input = GameControllerInput(connected: [controller], center: NotificationCenter(), batteryTicker: ticker)
        XCTAssertEqual(ticker.starts, [1])
        input.detach(controller)
        XCTAssertFalse(ticker.running)
    }

    // MARK: - The battery rule

    /// The snapshot pad reports no battery, as a pad without one does: the
    /// first steady sample sends its host the device's, and its card stays
    /// empty.
    func testAPadWithNoBatterySendsTheDevicesOnTheClockAndItsCardStaysEmpty() throws {
        let ticker = ManualTicker()
        let (controller, _) = try snapshotPad()
        XCTAssertNil(controller.battery, "the snapshot pad has no battery of its own")
        let device = BatteryReading(level: 55, state: .full)
        let input = GameControllerInput(
            connected: [controller],
            center: NotificationCenter(),
            batteryTicker: ticker,
            deviceBattery: FakeDeviceBattery(device)
        )
        let recorder = InputRecorder()
        input.processor.route(recorder.route)
        ticker.fire()
        XCTAssertEqual(recorder.batteries.map(\.reading), [device], "a second after the attach, the steady sample")
        XCTAssertNil(input.slots.first?.battery, "the card shows the pad's own battery, and it has none")
    }

    func testThePadsHostIsSentTheLowerBatteryAndItsCardKeepsThePadsOwn() throws {
        let (controller, _) = try snapshotPad()
        let device = BatteryReading(level: 60, state: .charging)
        let input = input(connected: [controller], deviceBattery: FakeDeviceBattery(device))
        let id = input.slotId(for: controller)
        let recorder = InputRecorder()
        input.processor.route(recorder.route)
        let low = BatteryReading(level: 20, state: .discharging)
        let high = BatteryReading(level: 90, state: .discharging)
        input.forwardBattery(deviceId: id, pad: low, poll: .steady)
        input.forwardBattery(deviceId: id, pad: high, poll: .steady)
        XCTAssertEqual(recorder.batteries.map(\.reading), [low, device], "the lower each time, with its own charge state")
        XCTAssertEqual(input.slots.first?.battery, high, "the card keeps the pad's own reading")
    }

    /// The watch forwards a change of what the host is sent: the pad's own
    /// charging is not it while the device's battery wins, the device's is.
    func testTheWatchFollowsTheChargeStateTheHostIsSent() throws {
        let (controller, _) = try snapshotPad()
        let device = FakeDeviceBattery(BatteryReading(level: 40, state: .discharging))
        let input = input(connected: [controller], deviceBattery: device)
        let id = input.slotId(for: controller)
        let recorder = InputRecorder()
        input.processor.route(recorder.route)
        input.forwardBattery(deviceId: id, pad: BatteryReading(level: 90, state: .discharging), poll: .steady)
        input.forwardBattery(deviceId: id, pad: BatteryReading(level: 90, state: .charging), poll: .watch)
        device.reading = BatteryReading(level: 40, state: .charging)
        input.forwardBattery(deviceId: id, pad: BatteryReading(level: 90, state: .charging), poll: .watch)
        XCTAssertEqual(
            recorder.batteries.map(\.reading),
            [BatteryReading(level: 40, state: .discharging), BatteryReading(level: 40, state: .charging)]
        )
    }

    func testNoBatteryOnEitherSideSendsNothing() throws {
        let (controller, _) = try snapshotPad()
        let input = input(connected: [controller])
        let recorder = InputRecorder()
        input.processor.route(recorder.route)
        input.emitBattery(deviceId: input.slotId(for: controller), poll: .steady)
        XCTAssertTrue(recorder.batteries.isEmpty)
    }
}
