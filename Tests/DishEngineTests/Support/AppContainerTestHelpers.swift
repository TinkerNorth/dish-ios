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

    var isWatchingApply: Bool {
        coordinators.binding.isWatchingApply
    }

    var hasApplyRollback: Bool {
        coordinators.binding.hasApplyRollback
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
        coordinators.custom.hasCustomMoonlightTask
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

    func setTestApplyState(target: ApplyTarget?, progress: ApplyProgress) {
        coordinators.binding.setTestApplyState(target: target, progress: progress)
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
