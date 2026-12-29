// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Bundled Layer-3 coordinators and shared leaf stores owned by `AppContainer`
/// so `AppContainer` remains a slim non-`@Observable` composition root (`<= 16` props).
@MainActor
struct DomainCoordinators {
    let reachability: any NetworkReachability
    let lowPower: LowPowerWatch
    let dimDrift: DimDriftWatch
    let streamSettings: StreamSettingsCoordinator
    let library: GameLibraryCoordinator
    let wol: WakeOnLanCoordinator
    let discovery: DiscoveryCoordinator
    let connections: ConnectionsCoordinator
    let pairing: PairingCoordinator
    let custom: CustomConnectionCoordinator
    let binding: BindingApplyCoordinator
    let bindingMemory: BindingMemoryCoordinator
    let inventory: ControllerInventoryCoordinator
    let desktopInput: PlayDesktopInputCoordinator
    let surface: PlaySurfaceCoordinator
    let screenOrchestrator: PlayScreenOrchestrator
    let setup: SetupWizardCoordinator
    let diagnostics: DiagnosticsAndReportCoordinator
    let supportTips: SupportTipsCoordinator
    let lifecycle: AppLifecycleCoordinator
}

@MainActor
struct CoreContainerInputs {
    let onboarding: OnboardingPreferenceStore
    let appearance: AppearancePreferenceStore
    let device: DevicePreferenceStore
    let streaming: StreamingPreferenceStore
    let clock: ClockSource
    let localNetwork: any LocalNetworkAccess
    let pads: ControllerStack
    let network: NetworkStack
    let tips: any TipStore
    let motionSensor: any MotionSensor
    let resendTicker: any Ticker
    let controllerDb: ControllerDbStore
    let screen: ScreenSessionManager
    let playOverlay: PlayOverlayController
    let diagnosticsLog: DiagnosticsLogStore
    let seams: AppContainerSeams
}

private struct CoreCoordinatorSet {
    let streamSettings: StreamSettingsCoordinator
    let library: GameLibraryCoordinator
    let wol: WakeOnLanCoordinator
    let discovery: DiscoveryCoordinator
    let connections: ConnectionsCoordinator
    let pairing: PairingCoordinator
    let custom: CustomConnectionCoordinator
    let binding: BindingApplyCoordinator
    let desktopInput: PlayDesktopInputCoordinator
    let surfaceDeps: PlaySurfaceDependencies
}

@MainActor
private func makeCoreCoordinators(_ inputs: CoreContainerInputs) -> CoreCoordinatorSet {
    let streamSettings = makeStreamSettingsCoordinator(inputs)
    let library = GameLibraryCoordinator(screen: inputs.screen, network: inputs.network)
    let discovery = DiscoveryCoordinator(onboarding: inputs.onboarding, localNetwork: inputs.localNetwork, network: inputs.network)
    let connections = ConnectionsCoordinator(network: inputs.network, onboarding: inputs.onboarding, screen: inputs.screen)
    let pairing = PairingCoordinator(network: inputs.network, screen: inputs.screen, device: inputs.device)
    let binding = BindingApplyCoordinator(pads: inputs.pads, network: inputs.network, applyBudgetTicker: inputs.seams.applyBudgetTicker)
    let desktopInput = makeDesktopInputCoordinator(inputs)
    let surfaceDeps = makePlaySurfaceDependencies(
        inputs: inputs,
        streamSettings: streamSettings,
        library: library,
        desktopInput: desktopInput
    )
    let wol = WakeOnLanCoordinator(
        network: inputs.network,
        quickSettings: streamSettings.quickSettings,
        wakeSender: inputs.seams.wakeSender
    )
    let custom = CustomConnectionCoordinator(
        network: inputs.network,
        pads: inputs.pads,
        connections: connections,
        pairing: pairing
    )
    return CoreCoordinatorSet(
        streamSettings: streamSettings,
        library: library,
        wol: wol,
        discovery: discovery,
        connections: connections,
        pairing: pairing,
        custom: custom,
        binding: binding,
        desktopInput: desktopInput,
        surfaceDeps: surfaceDeps
    )
}

@MainActor
func buildDomainCoordinators(_ inputs: CoreContainerInputs) -> DomainCoordinators {
    let seams = inputs.seams
    seams.reachability.start()
    let core = makeCoreCoordinators(inputs)
    let lowPower = LowPowerWatch(ticker: seams.lowPowerTicker)
    let dimDrift = DimDriftWatch(ticker: seams.dimDriftTicker)
    let tips = SupportTipsCoordinator(tips: inputs.tips)
    let lifecycle = makeLifecycleCoordinator(
        inputs: inputs,
        lowPower: lowPower,
        dimDrift: dimDrift,
        discovery: core.discovery,
        connections: core.connections,
        supportTips: tips
    )
    return DomainCoordinators(
        reachability: seams.reachability,
        lowPower: lowPower,
        dimDrift: dimDrift,
        streamSettings: core.streamSettings,
        library: core.library,
        wol: core.wol,
        discovery: core.discovery,
        connections: core.connections,
        pairing: core.pairing,
        custom: core.custom,
        binding: core.binding,
        bindingMemory: BindingMemoryCoordinator(pads: inputs.pads, network: inputs.network, binding: core.binding),
        inventory: makeInventoryCoordinator(inputs),
        desktopInput: core.desktopInput,
        surface: PlaySurfaceCoordinator(dependencies: core.surfaceDeps, playGraceTicker: seams.playGraceTicker),
        screenOrchestrator: PlayScreenOrchestrator(dependencies: core.surfaceDeps),
        setup: makeSetupCoordinator(inputs),
        diagnostics: makeDiagnosticsCoordinator(inputs),
        supportTips: tips,
        lifecycle: lifecycle
    )
}

@MainActor
private func makeDesktopInputCoordinator(_ inputs: CoreContainerInputs) -> PlayDesktopInputCoordinator {
    PlayDesktopInputCoordinator(
        pads: inputs.pads,
        network: inputs.network,
        screen: inputs.screen,
        playOverlay: inputs.playOverlay
    )
}

@MainActor
private func makeInventoryCoordinator(_ inputs: CoreContainerInputs) -> ControllerInventoryCoordinator {
    ControllerInventoryCoordinator(
        pads: inputs.pads,
        network: inputs.network,
        controllerDb: inputs.controllerDb,
        identity: inputs.seams.identity,
        devicePort: inputs.seams.devicePort
    )
}

@MainActor
private func makeSetupCoordinator(_ inputs: CoreContainerInputs) -> SetupWizardCoordinator {
    SetupWizardCoordinator(
        onboarding: inputs.onboarding,
        localNetwork: inputs.localNetwork,
        pads: inputs.pads,
        network: inputs.network
    )
}

@MainActor
private func makeStreamSettingsCoordinator(_ inputs: CoreContainerInputs) -> StreamSettingsCoordinator {
    let seams = inputs.seams
    let ephemeral = UserDefaults(suiteName: "dish.streamsettings.ephemeral") ?? UserDefaults()
    return StreamSettingsCoordinator(
        globalStreamSettings: seams.globalStreamSettings ?? GlobalStreamSettingsStore(defaults: ephemeral),
        quickSettings: seams.quickSettings ?? StreamQuickSettingsStore(defaults: ephemeral),
        perGameStreamSettings: seams.perGameStreamSettings ?? PerGameStreamSettingsStore(defaults: ephemeral),
        screen: inputs.screen,
        network: inputs.network,
        debounceTicker: seams.streamDebounceTicker
    )
}

@MainActor
private func makePlaySurfaceDependencies(
    inputs: CoreContainerInputs,
    streamSettings: StreamSettingsCoordinator,
    library: GameLibraryCoordinator,
    desktopInput: PlayDesktopInputCoordinator
) -> PlaySurfaceDependencies {
    let onScreen = OnScreenPad(
        feed: inputs.pads.source.processor.feed(for: onScreenSlotId),
        ticker: inputs.resendTicker,
        sensor: inputs.motionSensor
    )
    let battery = DeviceBatteryCadence(
        ticker: inputs.seams.batteryTicker,
        device: inputs.seams.deviceBattery,
        processor: inputs.pads.source.processor
    )
    return PlaySurfaceDependencies(
        onScreen: onScreen,
        onScreenBattery: battery,
        padArrange: inputs.seams.padArrange,
        pads: inputs.pads,
        network: inputs.network,
        screen: inputs.screen,
        playOverlay: inputs.playOverlay,
        streaming: inputs.streaming,
        streamSettings: streamSettings,
        library: library,
        desktopInput: desktopInput
    )
}

@MainActor
private func makeDiagnosticsCoordinator(_ inputs: CoreContainerInputs) -> DiagnosticsAndReportCoordinator {
    let seams = inputs.seams
    let bench = BenchStore(
        feedback: inputs.pads.source.feedback,
        processor: inputs.pads.source.processor,
        ticker: seams.benchTicker,
        clock: seams.benchClock
    )
    return DiagnosticsAndReportCoordinator(
        diagnostics: seams.diagnostics,
        diagnosticsLog: inputs.diagnosticsLog,
        bench: bench,
        controllerDb: inputs.controllerDb,
        pads: inputs.pads,
        network: inputs.network,
        localNetwork: inputs.localNetwork,
        environment: DiagnosticsEnvironment(
            pasteboard: seams.pasteboard,
            mailer: seams.mailer,
            diagnosticsFolder: seams.diagnosticsFolder,
            identity: seams.identity,
            deviceBattery: seams.deviceBattery,
            deviceConditions: seams.deviceConditions,
            devicePort: seams.devicePort,
            phoneHaptics: seams.phoneHaptics,
            now: seams.now
        )
    )
}

@MainActor
private func makeLifecycleCoordinator(
    inputs: CoreContainerInputs,
    lowPower: LowPowerWatch,
    dimDrift: DimDriftWatch,
    discovery: DiscoveryCoordinator,
    connections: ConnectionsCoordinator,
    supportTips: SupportTipsCoordinator
) -> AppLifecycleCoordinator {
    AppLifecycleCoordinator(dependencies: AppLifecycleDependencies(
        onboarding: inputs.onboarding,
        appearance: inputs.appearance,
        device: inputs.device,
        streaming: inputs.streaming,
        clock: inputs.clock,
        localNetwork: inputs.localNetwork,
        reachability: inputs.seams.reachability,
        supportTips: supportTips,
        lowPower: lowPower,
        dimDrift: dimDrift,
        diagnostics: inputs.seams.diagnostics,
        controllerDb: inputs.controllerDb,
        pads: inputs.pads,
        network: inputs.network,
        screen: inputs.screen,
        discovery: discovery,
        connections: connections
    ))
}

@MainActor
func wireDomainCoordinators(
    _ c: DomainCoordinators,
    network: NetworkStack,
    screen: ScreenSessionManager,
    playOverlay: PlayOverlayController
) {
    wireStreamInputAndWol(c, playOverlay: playOverlay)
    wireConnectionsAndDiscovery(c)
    wirePairingAndCustom(c)
    wireBindingAndInventory(c)
    wireSurfaceAndSetup(c)
    wireScreenAndLifecycle(c, network: network, screen: screen, playOverlay: playOverlay)
}

@MainActor
private func wireStreamInputAndWol(_ c: DomainCoordinators, playOverlay: PlayOverlayController) {
    c.streamSettings.onSessionModeChanged = { pcId, mode in
        if let mode {
            c.desktopInput.setSessionInputMode(mode, for: pcId)
        } else {
            c.desktopInput.clearExplicitSessionInputMode(for: pcId)
        }
    }
    c.streamSettings.onOverlayInteraction = { [weak playOverlay] in playOverlay?.noteInteraction() }
    c.streamSettings.onReconnectRequested = { c.connections.reconnect($0) }
    c.desktopInput.readPlatformFamily = { c.surface.platformFamily }
    c.desktopInput.readIsSceneActive = { c.discovery.isSceneActive }
    c.wol.onConnect = { c.connections.connect($0) }
    c.wol.onPressPlayAppTile = { c.screenOrchestrator.pressPlayAppTile(appId: $0, on: $1, cardStaysInView: $2) }
}

@MainActor
private func wireConnectionsAndDiscovery(_ c: DomainCoordinators) {
    c.discovery.readPlayScreenActive = { c.surface.playSource.state != nil }
    c.discovery.readSetupState = { c.setup.setup }
    c.discovery.onSyncDiagnostics = { c.lifecycle.syncDiagnosticsRunning() }
    c.connections.wire { hooks in
        hooks.onPairingRequired = { c.pairing.beginPairing($0) }
        hooks.onSlotRefused = { c.binding.slotRefused($0) }
        hooks.onSlotConfirmed = { c.binding.slotConfirmed(connectionId: $0, slotId: $1) }
        hooks.onClientChanged = { c.binding.clientChanged() }
        hooks.onPoolChanged = {
            c.binding.refreshRouting()
            c.discovery.syncContinuousDiscovery()
        }
        hooks.onLinksMoved = {
            c.custom.resolvePendingCustomSatellites()
            c.discovery.syncContinuousDiscovery()
        }
        hooks.onAttemptFailed = { id, failure in
            c.custom.handleAttemptFailed(for: id)
            c.binding.handleLinkFailed(for: id, failure: failure)
        }
        hooks.onDismissFailedApply = { c.binding.dismissFailedApply(on: $0) }
        hooks.onForgetSatellite = { id in
            c.binding.forgetApply(on: id)
            c.streamSettings.removeAllSettings(for: id)
            c.binding.refreshRouting()
        }
        hooks.onDisconnectMoonlight = { c.pairing.disconnectMoonlightHost($0) }
        hooks.onForgetMoonlight = { c.pairing.forgetMoonlightHost($0) }
    }
}

@MainActor
private func wirePairingAndCustom(_ c: DomainCoordinators) {
    c.pairing.wire { hooks in
        hooks.onMoonlightPoolChanged = {
            c.binding.wireMoonlightFeedback()
            c.binding.refreshRouting()
            c.discovery.syncContinuousDiscovery()
        }
        hooks.onResolveMoonlightLaunch = { c.streamSettings.resolveMoonlightLaunchParameters(hostId: $0, appId: $1) }
        hooks.onClearLiveSessionOverrides = { c.streamSettings.clearLiveSessionOverrides(for: $0) }
        hooks.onMoonlightPaired = { c.custom.handleMoonlightPaired(hostId: $0) }
        hooks.onSatellitePairingStarted = { c.custom.handleSatellitePairingStarted(for: $0) }
        hooks.onPairingCancelled = { c.custom.handlePairingCancelled(for: $0) }
        hooks.onForgetMoonlightHost = { id in
            c.binding.forgetApply(on: id)
            c.streamSettings.removeAllSettings(for: id)
        }
        hooks.onRefreshRouting = { c.binding.refreshRouting() }
    }
    c.custom.wire { hooks in
        hooks.isOnSetupDestinationStep = { c.setup.isOnDestinationStep }
        hooks.onAdvanceSetup = { c.setup.advanceFromCustomConnection(id: $0, kind: $1) }
        hooks.onClearLastDesired = { c.binding.clearLastDesired() }
        hooks.onRefreshRouting = { c.binding.refreshRouting() }
    }
}

@MainActor
private func wireBindingAndInventory(_ c: DomainCoordinators) {
    c.binding.wire { hooks in
        hooks.readOnScreenCapabilities = { c.surface.onScreenCapabilities }
        hooks.readForwardingFlags = { c.inventory.forwardingFlags(slotId: $0) }
        hooks.readPairedFacts = { c.connections.pairedFacts }
        hooks.onRememberPhysical = { c.inventory.rememberPhysicalControllerIfPresent($0) }
        hooks.onPushTrackpadPicks = { c.inventory.pushTrackpadPicks() }
        hooks.onSyncOnScreenBattery = { c.surface.syncOnScreenBattery() }
        hooks.onSyncDiscovery = { c.discovery.syncContinuousDiscovery() }
        hooks.onConnect = { c.connections.connect($0) }
        hooks.onStopReaching = { c.connections.stopReaching($0) }
        hooks.onClientChangedSync = {
            c.connections.clearNoticesOfLiveRows()
            c.custom.resolvePendingCustomSatellites()
            c.surface.syncPlaySessionPointer()
            c.surface.evaluatePlayLinkGuard()
        }
        hooks.onCheckSetupBluetooth = { c.setup.checkBluetoothControllerAttached() }
    }
    c.bindingMemory.readControllerFacts = { c.inventory.controllerFacts }
    c.bindingMemory.readPairedFacts = { c.connections.pairedFacts }
    c.inventory.wire { hooks in
        hooks.readOnScreenFact = { c.surface.onScreenFact }
        hooks.readPhoneSurfaces = { c.surface.phoneSurfaces(slotId: $0, capabilities: $1) }
        hooks.readPhoneSurface = { c.surface.phoneSurface(on: $0) }
        hooks.readDestination = { c.binding.destination(slotId: $0) }
        hooks.readStandingDestination = { c.binding.standingDestination(slotId: $0) }
        hooks.readApplyFact = { c.binding.applyFact }
        hooks.onUnbind = { c.binding.unbind(slotId: $0) }
        hooks.onRefreshRouting = { c.binding.refreshRouting() }
    }
}

@MainActor
private func wireSurfaceAndSetup(_ c: DomainCoordinators) {
    c.surface.wire { hooks in
        hooks.readDestination = { c.binding.destination(slotId: $0) }
        hooks.readMotionFact = { c.inventory.motionFact(slotId: $0) }
        hooks.readForwardingFlags = { c.inventory.forwardingFlags(slotId: $0) }
        hooks.onSetControllerFeature = { c.inventory.setControllerFeature(slotId: $0, $1, enabled: $2) }
        hooks.onReconnect = { c.connections.reconnect($0) }
        hooks.onPushSlotFlags = { c.binding.pushSlotFlags() }
        hooks.onSyncDiscovery = { c.discovery.syncContinuousDiscovery() }
        hooks.onClosePicturePlay = { c.screenOrchestrator.closePicturePlay() }
    }
    c.screenOrchestrator.wire(
        readAttemptNotice: { c.connections.attemptNotices.state[$0] },
        readPlatformFamily: { c.surface.platformFamily },
        onBind: { c.binding.bind(slotId: $0, to: $1) },
        onClosePlay: { c.surface.closePlay() }
    )
    c.setup.wire { hooks in
        hooks.onSyncDiscovery = { c.discovery.syncContinuousDiscovery() }
        hooks.onAdoptOnScreen = { c.surface.adoptOnScreen($0) }
        hooks.onSetEmulatedType = { c.inventory.setEmulatedType(slotId: $0, $1) }
        hooks.onBind = { c.binding.bind(slotId: $0, to: $1) }
        hooks.onCustomHostResolvedId = { c.custom.resolvedCustomHostId }
        hooks.onClearPendingCustomSetup = { c.custom.clearPendingSetupTracking() }
    }
}

@MainActor
private func wireScreenAndLifecycle(
    _ c: DomainCoordinators,
    network: NetworkStack,
    screen: ScreenSessionManager,
    playOverlay: PlayOverlayController
) {
    c.diagnostics.readControllerFacts = { c.inventory.controllerFacts }
    c.lifecycle.wire { hooks in
        hooks.readPlayScreenActive = { c.surface.playSource.state != nil }
        hooks.onClearAddedByAddressNotice = { c.custom.clearAddedByAddressNotice() }
        hooks.onCancelCustomConnection = { c.custom.cancelCustomConnection() }
        hooks.onNoteOverlayInteraction = { [weak playOverlay] in playOverlay?.noteInteraction() }
    }
    let wifi = network.wifi
    wifi.onScreenGrantChanged = { [weak screen] pcId, granted, reason in
        screen?.handleGrantChanged(pcId: pcId, granted: granted, denyReason: reason)
    }
    wifi.onScreenEpochNoticed = { [weak screen] pcId, epoch in
        screen?.handleEpochNoticed(pcId: pcId, epoch: epoch)
    }
    wifi.onConnectionDropped = { [weak screen] pcId in
        screen?.handleConnectionDropped(pcId: pcId)
    }
    let streamSettings = c.streamSettings
    playOverlay.bindActivePicture { [weak streamSettings] in
        streamSettings?.activePictureStreamPcId != nil
    }
}
