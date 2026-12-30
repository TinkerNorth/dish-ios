// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
@testable import DishEngine

/// White-box test inspection & convenience shims on `AppContainer` so
/// `DishEngineTests` can exercise coordinators and narrow UI stores without
/// widening `AppContainer`'s production surface.
@MainActor
extension AppContainer {
    var bindingProgress: ApplyProgress {
        coordinators.binding.bindingProgress
    }

    /// The whole, for a test that reads several slices at once.
    var shellFacts: ShellFacts {
        ShellFacts(
            controllers: controllersStore.controllersFacts,
            connections: connectionsStore.connectionsFacts,
            session: connectionsStore.sessionFacts,
            preferences: settingsStore.preferencesFacts,
            setup: controllersStore.setup,
            support: settingsStore.supportFacts,
            play: playStore.playFacts,
            diagnostics: diagnosticsStore.diagnosticsFacts,
            forwarding: controllersStore.forwardingFacts,
            steamBluetooth: controllersStore.steamBluetoothFacts,
            controllerDb: diagnosticsStore.controllerDbFacts
        )
    }

    var isWatchingApply: Bool {
        coordinators.binding.isWatchingApplyForTesting
    }

    var hasApplyRollback: Bool {
        coordinators.binding.hasApplyRollbackForTesting
    }

    var routing: InputRouting {
        coordinators.binding.routing
    }

    var attemptNotices: StateSource<[String: ConnectionFailure]> {
        coordinators.connections.attemptNotices
    }

    var reaching: StateSource<Set<String>> {
        coordinators.connections.reaching
    }

    var addedByAddress: DiscoveredServer? {
        coordinators.custom.stateSource.state.addedByAddress
    }

    var customSatelliteCompleted: Bool {
        coordinators.custom.stateSource.state.customSatelliteCompleted
    }

    var pairingTarget: DiscoveredServer? {
        coordinators.pairing.pairingTarget
    }

    var moonlightPairingTargetId: String? {
        coordinators.pairing.moonlightPairingTargetId
    }

    var moonlightPin: MoonlightPinPrompt? {
        coordinators.pairing.moonlightPin
    }

    var lastMoonlightEvent: MoonlightConnectionEvent? {
        coordinators.pairing.lastMoonlightEvent
    }

    var addingCustomMoonlight: Bool {
        coordinators.custom.stateSource.state.addingCustomMoonlight
    }

    var hasCustomMoonlightTask: Bool {
        coordinators.custom.hasCustomMoonlightTaskForTesting
    }

    var customMoonlightErrorAddress: String? {
        coordinators.custom.stateSource.state.customMoonlightErrorAddress
    }

    var customMoonlightCompleted: Bool {
        coordinators.custom.stateSource.state.customMoonlightCompleted
    }

    var isScanningOrDiscovering: Bool {
        coordinators.discovery.isScanningOrDiscovering
    }

    var hasActiveStreamingSession: Bool {
        coordinators.discovery.hasActiveStreamingSession
    }

    var onScreenCapabilities: ControllerCapabilities {
        coordinators.surface.onScreenCapabilities
    }

    func slotConfirmed(connectionId: String, slotId: String) {
        coordinators.binding.slotConfirmed(connectionId: connectionId, slotId: slotId)
    }

    func slotRefused(_ slotId: String) {
        coordinators.binding.slotRefused(slotId)
    }

    func dismissFailedApply(on connectionId: String) {
        coordinators.binding.dismissFailedApply(on: connectionId)
    }

    func recordNotice(_ failure: ConnectionFailure, for id: String) {
        coordinators.connections.recordNotice(failure, for: id)
    }

    func syncContinuousDiscovery() {
        coordinators.discovery.syncContinuousDiscovery()
    }

    func disconnectMoonlightHost(_ hostId: String) {
        coordinators.pairing.disconnectMoonlightHost(hostId)
    }

    func forgetMoonlightHost(_ hostId: String) {
        coordinators.pairing.forgetMoonlightHost(hostId)
    }

    func setMoonlightApp(_ hostId: String, appId: String, appName: String) {
        coordinators.pairing.setMoonlightApp(hostId, appId: appId, appName: appName)
    }

    func hasActiveLiveSessionOverrides(for pcId: String) -> Bool {
        coordinators.streamSettings.hasActiveLiveSessionOverrides(for: pcId)
    }

    var activePictureStreamPcId: String? {
        coordinators.streamSettings.activePictureStreamPcId
    }

    func perPcSparseSettings(for pcId: String) -> SparseStreamSettings {
        coordinators.streamSettings.perPcSparseSettings(for: pcId)
    }

    func updatePerPcSparseSettings(for pcId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        coordinators.streamSettings.updatePerPcSparseSettings(for: pcId, mutate)
    }

    func sessionInputMode(for pcId: String) -> SessionInputMode {
        coordinators.desktopInput.sessionInputMode(for: pcId)
    }

    func forwardingFlags(slotId: String) -> ForwardingFlags {
        coordinators.inventory.forwardingFlags(slotId: slotId)
    }

    var pairingAttempts: [String: PairingAttempt] {
        coordinators.pairing.pairingAttempts
    }

    func isWakingPc(_ pcId: String) -> Bool {
        coordinators.wol.isWakingPc(pcId)
    }

    func hasDualProtocolPeer(for pcId: String) -> Bool {
        coordinators.wol.hasDualProtocolPeer(for: pcId)
    }

    func scanMoonlightHosts() {
        coordinators.pairing.scanMoonlightHosts()
    }

    func leftMoonlightHosts() {
        coordinators.pairing.leftMoonlightHosts()
    }

    @discardableResult
    func addMoonlightHost(_ text: String) -> Bool {
        coordinators.pairing.addMoonlightHost(text)
    }

    func setMoonlightEmulatedType(slotId: String, _ type: Int?) {
        coordinators.pairing.setMoonlightEmulatedType(slotId: slotId, type)
    }

    func setPlayRumble(_ on: Bool) {
        coordinators.surface.setPlayRumble(on)
    }

    func setPlayMotion(_ on: Bool) {
        coordinators.surface.setPlayMotion(on)
    }

    func setPlayEmulateAs(_ pad: EmulatedPad) {
        coordinators.surface.setPlayEmulateAs(pad)
    }

    func openGamepad() {
        playStore.openPlay(.gamepad)
    }

    func openTouchpad() {
        playStore.openPlay(.touchpad)
    }

    func openMouse() {
        playStore.openPlay(.mouse)
    }

    func stopOnScreenGamepad() {
        playStore.closePlay()
    }
}
