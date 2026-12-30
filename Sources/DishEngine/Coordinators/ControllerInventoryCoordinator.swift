// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Layer-3 non-`@Observable` coordinator owning physical/offline controller
/// facts, forwarding flags, dead zones, trackpad picks, Steam BLE toggles,
/// and controller database record lookup.
@MainActor
package final class ControllerInventoryCoordinator {
    private let pads: ControllerStack
    private let network: NetworkStack
    private let controllerDb: ControllerDbStore
    private let identity: DeviceIdentity
    private let devicePort: DevicePort
    private var hooks = Hooks()

    struct Hooks {
        var readOnScreenFact: (@MainActor () -> [ControllerFact])?
        var readPhoneSurfaces: (@MainActor (String, ControllerCapabilities) -> [PlayScreen])?
        var readPhoneSurface: (@MainActor (String) -> PhoneSurface?)?
        var readDestination: (@MainActor (String) -> DestinationFact?)?
        var readStandingDestination: (@MainActor (String) -> DestinationFact?)?
        var readApplyFact: (@MainActor () -> ApplyFact?)?
        var onUnbind: (@MainActor (String) -> Void)?
        var onRefreshRouting: (@MainActor () -> Void)?
    }

    package init(
        pads: ControllerStack,
        network: NetworkStack,
        controllerDb: ControllerDbStore,
        identity: DeviceIdentity,
        devicePort: DevicePort
    ) {
        self.pads = pads
        self.network = network
        self.controllerDb = controllerDb
        self.identity = identity
        self.devicePort = devicePort
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    var controllersFacts: ControllersFacts {
        ControllersFacts(
            controllers: controllerFacts,
            attachedPads: attachedPadFacts,
            apply: hooks.readApplyFact?(),
            deadzones: pads.deadzones.state,
            port: devicePort
        )
    }

    var forwardingFacts: ForwardingFlags {
        pads.features.flags
    }

    var steamBluetoothFacts: SteamBluetoothStatus {
        steamBluetoothStatus(enabled: pads.steamSetting.enabled, radio: pads.steam.radio)
    }

    var hasPhysicalControllerConnected: Bool {
        pads.slots.contains(where: \.readable)
    }

    var controllerFacts: [ControllerFact] {
        let liveIds = Set(pads.slots.map(\.id))
        let offline = pads.remembered.controllers
            .filter { !liveIds.contains($0.id) }
            .map(offlineControllerFact)
        return pads.slots.map(controllerFact) + (hooks.readOnScreenFact?() ?? []) + offline
    }

    var attachedPadFacts: [AttachedPadFact] {
        pads.slots.filter(\.readable).map { slot in
            AttachedPadFact(
                id: slot.id,
                name: slot.name,
                family: slot.family.emulatedPad,
                link: slot.link,
                batteryPercent: slot.battery?.level
            )
        }
    }

    func controllerNames(for slotIds: [String]) -> [String] {
        let byId = Dictionary(uniqueKeysWithValues: controllerFacts.map { ($0.id, $0.name) })
        return slotIds.map { byId[$0] ?? $0 }
    }

    func rememberPhysicalControllerIfPresent(_ slotId: String) {
        guard slotId != onScreenSlotId,
              let slot = pads.slots.first(where: { $0.id == slotId }),
              slot.readable else { return }
        pads.remembered.remember(slot)
    }

    func forgetController(slotId: String) {
        guard slotId != onScreenSlotId else { return }
        hooks.onUnbind?(slotId)
        pads.remembered.forget(slotId: slotId)
        pads.names.setName("", for: slotId)
        pads.switches.forget(slotId: slotId)
        pads.types.clear(slotId)
        pads.trackpads.forget(slotId: slotId)
        pads.deadzones.reset(slotId)
        pads.perPcEmulation.forgetAll(slotId: slotId)
        applyDeadzones(slotId: slotId)
        hooks.onRefreshRouting?()
    }

    func forwardingFlags(slotId: String) -> ForwardingFlags {
        effectiveFlags(
            global: pads.features.flags,
            slot: slotPreferencesInForce(slotId),
            phoneSurface: hooks.readPhoneSurface?(slotId)
        )
    }

    func trackpadPick(slotId: String) -> TouchpadPick? {
        guard let slot = pads.slots.first(where: { $0.id == slotId }), slot.trackpads != .none else { return nil }
        let emulated = pads.types.typeFor(slotId) ?? slot.family.emulatedPad
        return effectiveTrackpadPick(
            stored: pads.trackpads.pick(for: slotId),
            trackpads: slot.trackpads,
            typeOffersDs4: emulated.hasTouchpad
        )
    }

    func setTrackpadPick(slotId: String, _ pick: TouchpadPick) {
        rememberPhysicalControllerIfPresent(slotId)
        pads.trackpads.setPick(pick, for: slotId)
        hooks.onRefreshRouting?()
    }

    func setSteamControllersOverBluetooth(_ on: Bool) {
        pads.steamSetting.setEnabled(on)
        switch on {
        case true: pads.steam.start()
        case false: pads.steam.stop()
        }
    }

    func resumeSteamControllers() {
        guard pads.steamSetting.enabled else { return }
        pads.steam.start()
    }

    func pushTrackpadPicks() {
        for slot in pads.steam.slots {
            guard let pick = trackpadPick(slotId: slot.id) else { continue }
            pads.steam.useTrackpadPick(pick, slotId: slot.id)
        }
    }

    func setControllerFeature(slotId: String, _ feature: SlotSwitch, enabled: Bool) {
        rememberPhysicalControllerIfPresent(slotId)
        pads.switches.set(feature, enabled, for: slotId)
        hooks.onRefreshRouting?()
    }

    func setControllerName(_ name: String, for slotId: String) {
        rememberPhysicalControllerIfPresent(slotId)
        pads.names.setName(name, for: slotId)
    }

    func rememberedEmulation(slotId: String, connectionId: String) -> EmulatedPad? {
        pads.perPcEmulation.remembered(slotId: slotId, connectionId: connectionId)
    }

    func setEmulatedType(slotId: String, _ pad: EmulatedPad) {
        rememberPhysicalControllerIfPresent(slotId)
        network.hub.setEmulatedType(slotId: slotId, pad)
        if let connectionId = network.hub.bindings[slotId] {
            pads.perPcEmulation.remember(pad, slotId: slotId, connectionId: connectionId)
        }
        let family = pads.slots.first { $0.id == slotId }?.family.emulatedPad
        if pad == family {
            pads.types.clear(slotId)
        } else {
            pads.types.setType(pad, for: slotId)
        }
        hooks.onRefreshRouting?()
    }

    func setRumbleForwarded(_ on: Bool) {
        pads.features.setRumble(on)
        hooks.onRefreshRouting?()
    }

    func setTouchpadForwarded(_ on: Bool) {
        pads.features.setTouchpad(on)
        hooks.onRefreshRouting?()
    }

    func setMotionForwarded(_ on: Bool) {
        pads.features.setMotion(on)
        hooks.onRefreshRouting?()
    }

    func setLightbarMode(_ mode: LightbarMode) {
        pads.features.setLightbarMode(mode)
        hooks.onRefreshRouting?()
    }

    func setStickDeadzone(percent: Int, slotId: String) {
        rememberPhysicalControllerIfPresent(slotId)
        let current = pads.deadzones.zones(for: slotId)
        pads.deadzones.setZones(current.withStickPercent(percent), for: slotId)
        applyDeadzones(slotId: slotId)
    }

    func setTriggerDeadzone(percent: Int, slotId: String) {
        rememberPhysicalControllerIfPresent(slotId)
        let current = pads.deadzones.zones(for: slotId)
        pads.deadzones.setZones(current.withTriggerPercent(percent), for: slotId)
        applyDeadzones(slotId: slotId)
    }

    func resetDeadzones(slotId: String) {
        pads.deadzones.reset(slotId)
        applyDeadzones(slotId: slotId)
    }

    func applyStoredDeadzones() {
        for slotId in pads.deadzones.state.keys {
            applyDeadzones(slotId: slotId)
        }
    }

    func motionFact(slotId: String) -> MotionFact {
        guard let connectionId = network.hub.bindings[slotId] else { return MotionFact(carries: false, status: nil) }
        let status = network.wifi.motionStatus.statusFor(SlotKey(connectionId: connectionId, slotId: slotId))
        return MotionFact(carries: sessionIsUp(network.hub.summary(connectionId)?.live), status: status)
    }

    func controllerRecordFact(_ source: PadSource?) -> ControllerRecordFact? {
        switch source {
        case let .bluetooth(vendorId, productId):
            bluetoothRecordFact(controllerIdentity(vendorId: vendorId, productId: productId))
        case .gameController, nil:
            nil
        }
    }

    private func bluetoothRecordFact(_ identityKey: String) -> ControllerRecordFact? {
        guard let record = controllerDb.index.record(bluetooth: identityKey) else { return nil }
        let issues = issuesShown(record.issues, transport: .bluetooth, host: identity.controllerHost)
        return ControllerRecordFact(id: record.id, verification: record.verification, issues: issues)
    }

    private func applyDeadzones(slotId: String) {
        pads.source.processor.setDeadzones(deviceId: slotId, processorZones(pads.deadzones.zones(for: slotId)))
    }

    private func slotPreferencesInForce(_ slotId: String) -> SlotPreferences {
        let stored = pads.switches.preferences(for: slotId)
        guard let pick = trackpadPick(slotId: slotId) else { return stored }
        return stored.with(.touchpad, pick.carriesSurface)
    }
}

private extension ControllerInventoryCoordinator {
    func controllerFact(_ slot: ControllerSlot) -> ControllerFact {
        let switches = slotPreferencesInForce(slot.id)
        let carried = offeredSwitches(capabilities: slot.capabilities, trackpads: slot.trackpads)
        return ControllerFact(
            id: slot.id,
            name: pads.names.name(for: slot.id) ?? slot.name,
            link: controllerLink(slot.link),
            batteryPercent: slot.battery?.level,
            batteryCharging: slot.battery?.state == .charging,
            connected: true,
            destination: hooks.readDestination?(slot.id),
            family: slot.family,
            emulateAs: pads.types.typeFor(slot.id) ?? slot.family.emulatedPad,
            features: carried.map { ControllerFeatureFact(feature: $0, enabled: switches.isOn($0)) },
            supported: slot.readable,
            motion: motionFact(slotId: slot.id),
            hostEmulation: network.hub.hostEmulation(slotId: slot.id),
            surfaces: hooks.readPhoneSurfaces?(slot.id, slot.capabilities) ?? [],
            trackpads: trackpadsFact(slot),
            source: slot.source,
            record: controllerRecordFact(slot.source)
        )
    }

    func offlineControllerFact(_ saved: RememberedController) -> ControllerFact {
        let switches = pads.switches.preferences(for: saved.id)
        let carried = offeredSwitches(capabilities: saved.capabilities, trackpads: saved.steamTrackpads)
        let emulated = pads.types.typeFor(saved.id) ?? saved.padFamily.emulatedPad
        let trackpads: TrackpadsFact? = saved.steamTrackpads == .none
            ? nil
            : TrackpadsFact(
                choices: trackpadPickChoices(saved.steamTrackpads),
                pick: effectiveTrackpadPick(
                    stored: pads.trackpads.pick(for: saved.id),
                    trackpads: saved.steamTrackpads,
                    typeOffersDs4: emulated.hasTouchpad
                )
            )
        return ControllerFact(
            id: saved.id,
            name: pads.names.name(for: saved.id) ?? saved.name,
            link: saved.padLink,
            batteryPercent: nil,
            batteryCharging: false,
            connected: false,
            destination: hooks.readStandingDestination?(saved.id),
            family: saved.padFamily,
            emulateAs: emulated,
            features: carried.map { ControllerFeatureFact(feature: $0, enabled: switches.isOn($0)) },
            supported: true,
            motion: MotionFact(carries: false, status: nil),
            hostEmulation: nil,
            surfaces: [],
            trackpads: trackpads,
            source: nil,
            record: nil
        )
    }

    func offeredSwitches(capabilities: ControllerCapabilities, trackpads: SteamTrackpads) -> [SlotSwitch] {
        let carried = SlotSwitch.allCases.filter { $0.isCarried(by: capabilities) }
        guard trackpads != .none else { return carried }
        return carried.filter { $0 != .touchpad }
    }

    func trackpadsFact(_ slot: ControllerSlot) -> TrackpadsFact? {
        guard let pick = trackpadPick(slotId: slot.id) else { return nil }
        return TrackpadsFact(choices: trackpadPickChoices(slot.trackpads), pick: pick)
    }
}

func controllerLink(_ link: PadLink) -> ControllerLink {
    switch link {
    case .usbC: .usbC
    case .bluetooth: .bluetooth
    }
}
