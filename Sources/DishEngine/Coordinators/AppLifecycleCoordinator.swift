// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// A page that needs something running only while it is on screen.
package enum ShownPage: Hashable {
    case home
    case connections
    case setupPickPC
    case support
    case dim
    case play
    case diagnostics
    case controller
    case editBinding
    case pcDetail
    case addByAddress
}

struct AppLifecycleDependencies {
    let onboarding: OnboardingPreferenceStore
    let appearance: AppearancePreferenceStore
    let device: DevicePreferenceStore
    let streaming: StreamingPreferenceStore
    let clock: ClockSource
    let localNetwork: any LocalNetworkAccess
    let reachability: any NetworkReachability
    let supportTips: SupportTipsCoordinator
    let lowPower: LowPowerWatch
    let dimDrift: DimDriftWatch
    let diagnostics: DiagnosticsSource
    let controllerDb: ControllerDbStore
    let pads: ControllerStack
    let network: NetworkStack
    let screen: ScreenSessionManager
    let discovery: DiscoveryCoordinator
    let connections: ConnectionsCoordinator
}

/// Layer-3 non-`@Observable` coordinator owning scene foreground/inactive/background
/// transitions, low-power OLED dim scheduling, page-scoped clock/diagnostics gating,
/// and user preferences.
@MainActor
package final class AppLifecycleCoordinator {
    let dimAllowed = StateSource<Bool>(initial: false)

    private let deps: AppLifecycleDependencies
    private var hooks = Hooks()

    struct Hooks {
        var readPlayScreenActive: (@MainActor () -> Bool)?
        var onClearAddedByAddressNotice: (@MainActor () -> Void)?
        var onCancelCustomConnection: (@MainActor () -> Void)?
        var onNoteOverlayInteraction: (@MainActor () -> Void)?
    }

    init(dependencies: AppLifecycleDependencies) {
        deps = dependencies
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    var clockNow: Date {
        deps.clock.state
    }

    var reachabilityStatus: NetworkPathStatus {
        deps.reachability.status
    }

    var reachabilityLinkKind: ViewerLinkKind {
        deps.reachability.linkKind
    }

    var preferencesFacts: PreferencesFacts {
        let streaming = deps.streaming.state
        return PreferencesFacts(
            deviceName: deps.device.state,
            keepScreenOn: streaming.keepScreenOn,
            dimAfter: streaming.dimAfter,
            appearance: deps.appearance.state,
            crashReportingEnabled: streaming.crashReportingEnabled
        )
    }

    var telemetryHudMode: TelemetryHudMode {
        deps.streaming.state.telemetryHudMode
    }

    var lowPowerDue: Bool {
        deps.lowPower.isDue
    }

    var hasLiveBoundController: Bool {
        sessionProjector.hasLiveBoundController
    }

    var hasLiveSession: Bool {
        sessionProjector.hasLiveSession
    }

    var connectionsBadgeCount: Int {
        sessionProjector.connectionsBadgeCount
    }

    var hasTroubledSession: Bool {
        sessionProjector.hasTroubledSession
    }

    var sessionFacts: SessionFacts {
        sessionProjector.sessionFacts
    }

    var liveSessions: [SessionFact] {
        sessionProjector.liveSessions
    }

    var liveSessionsWithoutLatency: [SessionFact] {
        sessionProjector.liveSessionsWithoutLatency
    }

    func setDeviceName(_ name: String) {
        deps.device.setDeviceName(name)
    }

    func setKeepScreenOn(_ enabled: Bool) {
        deps.streaming.setKeepScreenOn(enabled)
    }

    func setDimAfter(_ delay: DimDelay) {
        deps.streaming.setDimAfter(delay)
    }

    func setAppearance(_ appearance: Appearance) {
        deps.appearance.setAppearance(appearance)
    }

    func setCrashReportingEnabled(_ enabled: Bool) {
        deps.streaming.setCrashReportingEnabled(enabled)
    }

    func setPlayTelemetryHudEnabled(_ enabled: Bool) {
        deps.streaming.setPlayTelemetryHudEnabled(enabled)
    }

    func setTelemetryHudMode(_ mode: TelemetryHudMode) {
        deps.streaming.setTelemetryHudMode(mode)
        hooks.onNoteOverlayInteraction?()
    }

    func cyclePictureTelemetryHudMode() {
        setTelemetryHudMode(deps.streaming.state.telemetryHudMode.next)
    }

    func reconnectPrimary() {
        guard let targetId = sessionProjector.primaryReconnectTargetId else { return }
        reconnectSession(targetId)
    }

    func reconnectSession(_ id: String) {
        guard !ConnectionHub.isMoonlight(id) else { return deps.network.moonlight.retrySessions(hostId: id) }
        deps.connections.reconnect(id)
    }

    func reconnectAllFailed() {
        var retriedMoonlight = false
        for item in liveSessionsWithoutLatency where isSessionTroubled(item.phase) {
            if ConnectionHub.isMoonlight(item.id) {
                if !retriedMoonlight {
                    deps.network.moonlight.retrySessions()
                    retriedMoonlight = true
                }
            } else {
                deps.connections.reconnect(item.id)
            }
        }
    }

    @discardableResult
    func disconnectAllSessions() -> Int {
        var targets: [String] = []
        var seen: Set<String> = []
        for row in deps.network.hub.connectionsWithoutLatency
            where sessionIsUp(row.live) || row.live == .connecting
        {
            if seen.insert(row.id).inserted {
                targets.append(row.id)
            }
        }
        for id in targets {
            deps.connections.disconnect(id)
        }
        return targets.count
    }

    func enteredInactive() {
        deps.discovery.isSceneActive = false
        deps.pads.source.processor.zeroAndSendAll()
        deps.localNetwork.pauseWatch()
        deps.discovery.syncContinuousDiscovery()
    }

    func enteredBackground(onNetworkDone: (@MainActor () -> Void)? = nil) {
        deps.discovery.isSceneActive = false
        deps.pads.source.processor.zeroAndSendAll()
        deps.localNetwork.pauseWatch()
        deps.discovery.syncContinuousDiscovery()
        let keptSoundIds = deps.screen.enteredBackground()
        deps.network.wifi.closeSessionsForBackground(excluding: keptSoundIds, onComplete: onNetworkDone)
        deps.network.moonlight.stopSessionsForBackground()
        deps.controllerDb.pause()
    }

    func enteredForeground() {
        deps.discovery.isSceneActive = true
        deps.network.wifi.resumeInForeground()
        deps.network.moonlight.resumeInForeground()
        deps.screen.enteredForeground()
        deps.controllerDb.resume()
        if deps.localNetwork.status == .denied {
            deps.localNetwork.resumeWatchIfDenied()
            if deps.onboarding.state.localNetworkPrimed {
                deps.localNetwork.scan()
            }
        }
        deps.discovery.syncContinuousDiscovery()
    }

    func touched() {
        deps.lowPower.touched()
    }

    func setDimAllowed(_ allowed: Bool) {
        dimAllowed.setState(allowed)
        syncLowPower()
    }

    func lowPowerHandled() {
        deps.lowPower.handled()
    }

    func observeLowPower() {
        withObservationTracking {
            _ = liveSessionsWithoutLatency
            _ = deps.streaming.state.dimAfter
            _ = deps.streaming.state.keepScreenOn
            _ = dimAllowed.state
            _ = deps.screen.activePicturePcId
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                syncLowPower()
                observeLowPower()
            }
        }
    }

    @discardableResult
    func pageAppeared(_ page: ShownPage) -> Task<Void, Never>? {
        deps.discovery.markPageAppeared(page)
        defer {
            deps.discovery.syncContinuousDiscovery()
            syncDiagnosticsRunning()
        }
        switch page {
        case .home, .pcDetail:
            syncClockRunning()
            return nil
        case .connections:
            syncClockRunning()
            deps.discovery.scanIfPrimed()
            return nil
        case .editBinding, .setupPickPC:
            deps.discovery.scanIfPrimed()
            return nil
        case .dim:
            syncClockRunning()
            deps.dimDrift.start()
            return nil
        case .support:
            return deps.supportTips.loadTips()
        case .addByAddress:
            hooks.onClearAddedByAddressNotice?()
            return nil
        case .play, .diagnostics, .controller:
            return nil
        }
    }

    func pageDisappeared(_ page: ShownPage) {
        deps.discovery.markPageDisappeared(page)
        switch page {
        case .home, .connections, .pcDetail:
            syncClockRunning()
        case .dim:
            syncClockRunning()
            deps.dimDrift.stop()
        case .addByAddress:
            hooks.onCancelCustomConnection?()
        case .play, .setupPickPC, .editBinding, .support, .diagnostics, .controller:
            break
        }
        deps.discovery.syncContinuousDiscovery()
        syncDiagnosticsRunning()
    }

    func syncDiagnosticsRunning() {
        let visible = deps.discovery.visiblePages
        let onLiveHome = visible.contains(.home) && deps.discovery.hasActiveStreamingSession
        let needsDiagnostics = !visible.isDisjoint(with: [.diagnostics, .controller, .pcDetail]) || onLiveHome
        if needsDiagnostics {
            deps.diagnostics.start()
        } else {
            deps.diagnostics.stop()
        }
    }

    func shutdown() {
        deps.clock.stop()
        deps.dimDrift.stop()
        deps.lowPower.rest()
        deps.diagnostics.stop()
        deps.reachability.stop()
        deps.localNetwork.pauseWatch()
        deps.controllerDb.pause()
        deps.pads.steam.stop()
        deps.network.wifi.stopContinuousDiscovery()
        deps.network.moonlight.stopContinuousDiscovery()
        deps.network.moonlight.cancelScan()
    }

    private var sessionProjector: LiveSessionProjector {
        LiveSessionProjector(
            network: deps.network,
            pads: deps.pads,
            connections: deps.connections,
            lowPower: deps.lowPower,
            dimDrift: deps.dimDrift,
            isPlayScreenActive: { [weak self] in self?.hooks.readPlayScreenActive?() ?? false }
        )
    }

    private func syncLowPower() {
        let held = screenHeld(sessions: liveSessionsWithoutLatency, keepScreenOn: deps.streaming.state.keepScreenOn)
        let showingPicture = deps.screen.activePicturePcId != nil
        deps.lowPower.arm(deps.streaming.state.dimAfter, while: held && dimAllowed.state && !showingPicture)
    }

    private func syncClockRunning() {
        let needsClock = !deps.discovery.visiblePages.isDisjoint(with: [.home, .connections, .pcDetail, .dim])
        if needsClock {
            deps.clock.start()
        } else {
            deps.clock.stop()
        }
    }
}
