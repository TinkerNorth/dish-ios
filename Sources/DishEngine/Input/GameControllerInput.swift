// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController
import Observation
import os

/// Bridges GameController.framework into the input processor: one full
/// report per value change, plus the motion, touchpad and battery streams,
/// and the rumble, light-bar, trigger and player-index return paths.
@MainActor
@Observable
package final class GameControllerInput: ControllerSource {
    nonisolated static let log = Logger(subsystem: "com.tinkernorth.dish", category: "GC")
    nonisolated static let slotIdPrefix = "gc:"
    nonisolated static let unknownVendor = "unknown"

    package private(set) var slots: [ControllerSlot] = []

    package let processor: GamepadInputProcessor
    package let feedback: PadFeedback
    let padActuators: PadActuators
    @ObservationIgnored private let batteryMonitor: ControllerBatteryMonitor
    @ObservationIgnored private var controllersById: [String: GCController] = [:]
    @ObservationIgnored private var handlerQueues: [String: DispatchSerialQueue] = [:]
    @ObservationIgnored private var controllerIds: [ObjectIdentifier: String] = [:]
    @ObservationIgnored private var observers: [NotificationCenter.ObservationToken] = []
    @ObservationIgnored private let center: NotificationCenter

    package init(
        connected: [GCController] = GCController.controllers(),
        center: NotificationCenter = .default,
        batteryTicker: any Ticker,
        deviceBattery: any DeviceBattery = InertDeviceBattery()
    ) {
        let actuators = PadActuators(queue: ThreadRole.feedback.queue(label: "dish.feedback", qos: .userInteractive))
        let proc = GamepadInputProcessor()
        padActuators = actuators
        feedback = PadFeedback(actuators: actuators, queue: actuators.queue)
        processor = proc
        self.center = center
        batteryMonitor = ControllerBatteryMonitor(ticker: batteryTicker, deviceBattery: deviceBattery, processor: proc)
        observers.append(center.addObserver(of: GCController.self, for: .didConnect) { [weak self] message in
            self?.attach(message.controller)
        })
        observers.append(center.addObserver(of: GCController.self, for: .didDisconnect) { [weak self] message in
            self?.detach(message.controller)
        })
        for controller in connected {
            attach(controller)
        }
    }

    var deviceBattery: any DeviceBattery {
        batteryMonitor.deviceBattery
    }

    isolated deinit {
        for observer in observers {
            center.removeObserver(observer)
        }
        batteryMonitor.stopAll()
        padActuators.shutdownAll()
    }

    // MARK: - Attach / Detach

    package func attach(_ controller: GCController) {
        guard !Self.isSystemRemote(controller) else { return }
        let id = slotId(for: controller)
        guard let pad = controller.extendedGamepad else {
            recordSlot(ControllerSlot(
                id: id,
                name: Self.name(of: controller),
                link: Self.link(of: controller),
                readable: false,
                source: .gameController(category: controller.productCategory)
            ))
            return
        }
        let feed = processor.feed(for: id)
        controller.handlerQueue = handlerQueue(for: id)
        recordSlot(ControllerSlot(
            id: id,
            name: Self.name(of: controller),
            link: Self.link(of: controller),
            capabilities: GameControllerProfileMapper.detectCapabilities(controller, pad: pad),
            family: Self.family(of: controller),
            source: .gameController(category: controller.productCategory)
        ))
        GameControllerProfileMapper.installReportHandler(pad: pad, feed: feed)
        GameControllerProfileMapper.installMotionHandler(controller: controller, feed: feed)
        GameControllerProfileMapper.installTouchpadHandlers(pad: pad, feed: feed)
        batteryMonitor.start(
            deviceId: id,
            controllerFor: { [weak self] in self?.controllersById[$0] },
            onDisplayBattery: { [weak self] targetId, reading in
                self?.updateDisplayBattery(reading, for: targetId)
            }
        )
    }

    package func detach(_ controller: GCController) {
        guard let id = controllerIds.removeValue(forKey: ObjectIdentifier(controller)) else { return }
        controller.extendedGamepad?.valueChangedHandler = nil
        controller.motion?.valueChangedHandler = nil
        if let pad = controller.extendedGamepad, let touchpad = GameControllerProfileMapper.touchpadInputs(pad) {
            touchpad.primary.valueChangedHandler = nil
            touchpad.secondary.valueChangedHandler = nil
            touchpad.button.valueChangedHandler = nil
        }
        slots.removeAll { $0.id == id }
        processor.remove(deviceId: id)
        feedback.stopRumble(for: id)
        fileController(nil, for: id)
        batteryMonitor.stop(deviceId: id)
    }

    package func handlerQueue(for id: String) -> DispatchSerialQueue {
        if let queue = handlerQueues[id] {
            return queue
        }
        let queue = ThreadRole.input.queue(label: "com.tinkernorth.dish.input.\(id)", qos: .userInteractive)
        handlerQueues[id] = queue
        return queue
    }

    package func slotId(for controller: GCController) -> String {
        let id = controllerIds[ObjectIdentifier(controller)] ?? stableId(for: controller)
        controllerIds[ObjectIdentifier(controller)] = id
        fileController(controller, for: id)
        return id
    }

    func emitBattery(deviceId: String, poll: BatteryPoll) {
        batteryMonitor.emit(deviceId: deviceId, controller: controllersById[deviceId], poll: poll) { reading in
            updateDisplayBattery(reading, for: deviceId)
        }
    }

    func forwardBattery(deviceId: String, pad: BatteryReading?, poll: BatteryPoll) {
        batteryMonitor.forward(deviceId: deviceId, pad: pad, poll: poll) { reading in
            updateDisplayBattery(reading, for: deviceId)
        }
    }

    func fileController(_ controller: GCController?, for id: String) {
        controllersById[id] = controller
        padActuators.file(controller.map(ObjectIdentifier.init), for: id)
    }

    private func updateDisplayBattery(_ reading: BatteryReading, for deviceId: String) {
        guard let index = slots.firstIndex(where: { $0.id == deviceId }), slots[index].battery != reading else { return }
        slots[index].battery = reading
    }

    private func recordSlot(_ slot: ControllerSlot) {
        if let index = slots.firstIndex(where: { $0.id == slot.id }) {
            slots[index] = slot
        } else {
            slots.append(slot)
        }
        Self.log.info("""
        DEVCAPS id=\(slot.id, privacy: .public) family=\(String(describing: slot.family), privacy: .public) \
        readable=\(slot.readable) motion=\(slot.capabilities.hasMotion) touchpad=\(slot.capabilities.hasTouchpad) \
        rumble=\(slot.capabilities.hasRumble) lightbar=\(slot.capabilities.hasLightbar) \
        battery=\(slot.capabilities.hasBattery) triggerEffects=\(slot.capabilities.hasTriggerEffects) \
        playerLeds=\(slot.capabilities.hasPlayerLeds) extendedButtons=\(slot.capabilities.hasExtendedButtons)
        """)
    }

    private func stableId(for controller: GCController) -> String {
        let vendor = controller.vendorName ?? Self.unknownVendor
        let base = "\(Self.slotIdPrefix)\(vendor):\(controller.productCategory)"
        return lowestFreeSlotId(base: base, taken: Set(controllerIds.values))
    }

    static func isSystemRemote(_ controller: GCController) -> Bool {
        guard !controller.isSnapshot else { return false }
        return shouldIgnoreSystemRemote(
            hasExtendedGamepad: controller.extendedGamepad != nil,
            hasMicroGamepad: controller.microGamepad != nil
        )
    }

    package static func shouldIgnoreSystemRemote(hasExtendedGamepad: Bool, hasMicroGamepad: Bool) -> Bool {
        !hasExtendedGamepad && hasMicroGamepad
    }

    static func family(of controller: GCController) -> PadFamily {
        padFamily(productCategory: controller.productCategory, vendorName: controller.vendorName)
    }

    static func name(of controller: GCController) -> String {
        controller.vendorName ?? controller.productCategory
    }

    static func link(of controller: GCController) -> PadLink {
        controller.isAttachedToDevice ? .usbC : .bluetooth
    }
}
