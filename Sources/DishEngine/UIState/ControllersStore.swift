// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Thin Layer-4 `@Observable` UI store exposing physical/on-screen controller
/// facts, forwarding flags, Steam Bluetooth status, PadArrange preferences,
/// binding & setup wizard intents (`ERR-R4-17`: 4 flat refs).
@MainActor
@Observable
package final class ControllersStore {
    @ObservationIgnored private let inventory: ControllerInventoryCoordinator
    @ObservationIgnored private let binding: BindingApplyCoordinator
    @ObservationIgnored private let bindingMemory: BindingMemoryCoordinator
    @ObservationIgnored private let setupCoordinator: SetupWizardCoordinator
    @ObservationIgnored private let surface: PlaySurfaceCoordinator

    init(
        inventory: ControllerInventoryCoordinator,
        binding: BindingApplyCoordinator,
        bindingMemory: BindingMemoryCoordinator,
        setupCoordinator: SetupWizardCoordinator,
        surface: PlaySurfaceCoordinator
    ) {
        self.inventory = inventory
        self.binding = binding
        self.bindingMemory = bindingMemory
        self.setupCoordinator = setupCoordinator
        self.surface = surface
    }

    // MARK: - Facts

    package var controllersFacts: ControllersFacts {
        inventory.controllersFacts
    }

    package var forwardingFacts: ForwardingFlags {
        inventory.forwardingFacts
    }

    package var steamBluetoothFacts: SteamBluetoothStatus {
        inventory.steamBluetoothFacts
    }

    package var setup: SetupState? {
        setupCoordinator.setup
    }

    package var onScreenPadPreferences: OnScreenPadPreferencesFact {
        surface.onScreenPadPreferences
    }

    package var hasPhysicalControllerConnected: Bool {
        inventory.hasPhysicalControllerConnected
    }

    package func controllerNames(for slotIds: [String]) -> [String] {
        inventory.controllerNames(for: slotIds)
    }

    package func rememberedEmulation(slotId: String, connectionId: String) -> EmulatedPad? {
        inventory.rememberedEmulation(slotId: slotId, connectionId: connectionId)
    }

    package func rememberedEmulations(slotId: String) -> [String: EmulatedPad] {
        bindingMemory.rememberedEmulations(slotId: slotId)
    }

    package func unifiedBindingDraftSeed(slotId: String, preselectedPcId: String? = nil) -> BindingDraftSeed {
        bindingMemory.unifiedBindingDraftSeed(slotId: slotId, preselectedPcId: preselectedPcId)
    }

    package func forwardingFlags(slotId: String) -> ForwardingFlags {
        inventory.forwardingFlags(slotId: slotId)
    }

    // MARK: - Binding & Controller Intents

    package func bind(slotId: String, to connectionId: String) {
        binding.bind(slotId: slotId, to: connectionId)
    }

    package func applyBindingDraft(
        slotId: String,
        connectionId: String,
        emulateAs: EmulatedPad,
        hostEmulateType: Int? = nil
    ) {
        binding.applyBindingDraft(
            slotId: slotId,
            connectionId: connectionId,
            emulateAs: emulateAs,
            hostEmulateType: hostEmulateType
        )
    }

    package func unbind(slotId: String) {
        binding.unbind(slotId: slotId)
    }

    package func dismissApply() {
        binding.dismissApply()
    }

    package func undoAutoBoundControllers(_ slotIds: [String]) {
        binding.undoAutoBoundControllers(slotIds)
    }

    package func forgetController(slotId: String) {
        inventory.forgetController(slotId: slotId)
    }

    package func setControllerFeature(slotId: String, _ feature: SlotSwitch, enabled: Bool) {
        inventory.setControllerFeature(slotId: slotId, feature, enabled: enabled)
    }

    package func setControllerName(_ name: String, for slotId: String) {
        inventory.setControllerName(name, for: slotId)
    }

    package func setEmulatedType(slotId: String, _ pad: EmulatedPad) {
        inventory.setEmulatedType(slotId: slotId, pad)
    }

    package func setTrackpadPick(slotId: String, _ pick: TouchpadPick) {
        inventory.setTrackpadPick(slotId: slotId, pick)
    }

    package func setRumbleForwarded(_ on: Bool) {
        inventory.setRumbleForwarded(on)
    }

    package func setTouchpadForwarded(_ on: Bool) {
        inventory.setTouchpadForwarded(on)
    }

    package func setMotionForwarded(_ on: Bool) {
        inventory.setMotionForwarded(on)
    }

    package func setLightbarMode(_ mode: LightbarMode) {
        inventory.setLightbarMode(mode)
    }

    package func setSteamControllersOverBluetooth(_ on: Bool) {
        inventory.setSteamControllersOverBluetooth(on)
    }

    package func setStickDeadzone(percent: Int, slotId: String) {
        inventory.setStickDeadzone(percent: percent, slotId: slotId)
    }

    package func setTriggerDeadzone(percent: Int, slotId: String) {
        inventory.setTriggerDeadzone(percent: percent, slotId: slotId)
    }

    package func resetDeadzones(slotId: String) {
        inventory.resetDeadzones(slotId: slotId)
    }

    package func setPadSkin(_ skin: PadSkin) {
        surface.padArrange.setSkin(skin)
    }

    package func updatePadCluster(
        skin: PadSkin,
        orientation: PadArrangeOrientation,
        cluster: PadCluster,
        offsetX: Double,
        offsetY: Double,
        scale: Double,
        visible: Bool
    ) {
        surface.padArrange.update(skin: skin, orientation: orientation, cluster: cluster) { layout in
            layout.offsetX = offsetX
            layout.offsetY = offsetY
            layout.scale = scale
            layout.visible = visible
        }
    }

    package func resetPadArrange(skin: PadSkin, orientation: PadArrangeOrientation) {
        surface.padArrange.reset(skin: skin, orientation: orientation)
    }

    // MARK: - Setup Wizard Intents

    package func startSetup(_ start: SetupStart) {
        setupCoordinator.startSetup(start)
    }

    package func endSetup() {
        setupCoordinator.endSetup()
    }

    package func setupNext() {
        setupCoordinator.setupNext()
    }

    package func setupBack() {
        setupCoordinator.setupBack()
    }

    package func setupSkip() {
        setupCoordinator.setupSkip()
    }

    package func pickSetupInput(_ kind: InputKind) {
        setupCoordinator.pickSetupInput(kind)
    }

    package func answerLocalNetwork(allowed: Bool) {
        setupCoordinator.answerLocalNetwork(allowed: allowed)
    }

    package func pickSetupDestination(_ pick: DestinationPick) {
        setupCoordinator.pickSetupDestination(pick)
    }

    package func setSetupEmulateAs(_ pad: EmulatedPad) {
        setupCoordinator.setSetupEmulateAs(pad)
    }

    package func setSetupMotion(_ on: Bool) {
        setupCoordinator.setSetupMotion(on)
    }

    package func bindSetup() {
        setupCoordinator.bindSetup()
    }
}
