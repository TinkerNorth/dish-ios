// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Connects inter-coordinator hooks strictly via narrow `[weak ...]` captures
/// (zero strong captures of `DomainCoordinators` or `AppContainer`) so tearing
/// down `AppContainer` releases the full object graph cleanly with zero cycles.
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
    c.streamSettings.onSessionModeChanged = { [weak desktopInput = c.desktopInput] pcId, mode in
        if let mode {
            desktopInput?.setSessionInputMode(mode, for: pcId)
        } else {
            desktopInput?.clearExplicitSessionInputMode(for: pcId)
        }
    }
    c.streamSettings.onOverlayInteraction = { [weak playOverlay] in playOverlay?.noteInteraction() }
    c.streamSettings.onReconnectRequested = { [weak connections = c.connections] in connections?.reconnect($0) }
    c.desktopInput.readPlatformFamily = { [weak surface = c.surface] in surface?.platformFamily ?? .iPhone }
    c.desktopInput.readIsSceneActive = { [weak discovery = c.discovery] in discovery?.isSceneActive ?? false }
    c.wol.onConnect = { [weak connections = c.connections] in connections?.connect($0) }
    c.wol.onPressPlayAppTile = { [weak orch = c.screenOrchestrator] in
        orch?.pressPlayAppTile(appId: $0, on: $1, cardStaysInView: $2)
    }
}

@MainActor
private func wireConnectionsAndDiscovery(_ c: DomainCoordinators) {
    c.discovery.readPlayScreenActive = { [weak surface = c.surface] in surface?.isPlayOpen ?? false }
    c.discovery.readSetupState = { [weak setup = c.setup] in setup?.setup }
    c.discovery.onSyncDiagnostics = { [weak lifecycle = c.lifecycle] in lifecycle?.syncDiagnosticsRunning() }
    c.connections.wire { hooks in
        hooks.onPairingRequired = { [weak pairing = c.pairing] in pairing?.beginPairing($0) }
        hooks.onSlotRefused = { [weak binding = c.binding] in binding?.slotRefused($0) }
        hooks.onSlotConfirmed = { [weak binding = c.binding] in binding?.slotConfirmed(connectionId: $0, slotId: $1) }
        hooks.onClientChanged = { [weak binding = c.binding] in binding?.clientChanged() }
        hooks.onPoolChanged = { [weak routes = c.routes, weak discovery = c.discovery, weak wol = c.wol] in
            routes?.refresh()
            discovery?.syncContinuousDiscovery()
            wol?.reconcileOnlineHosts()
        }
        hooks.onLinksMoved = { [weak custom = c.custom, weak discovery = c.discovery, weak wol = c.wol] in
            custom?.resolvePendingCustomSatellites()
            discovery?.syncContinuousDiscovery()
            wol?.reconcileOnlineHosts()
        }
        hooks.onAttemptFailed = { [weak custom = c.custom, weak binding = c.binding] id, failure in
            custom?.handleAttemptFailed(for: id)
            binding?.handleLinkFailed(for: id, failure: failure)
        }
        hooks.onDismissFailedApply = { [weak binding = c.binding] in binding?.dismissFailedApply(on: $0) }
        hooks.onForgetSatellite = makeForgetSatelliteHook(c)
        hooks.onDisconnectMoonlight = { [weak hosts = c.moonlightHosts] in hosts?.disconnect($0) }
        hooks.onForgetMoonlight = { [weak hosts = c.moonlightHosts] in hosts?.forget($0) }
        hooks.readWakePhase = { [weak wol = c.wol] in wol?.wakePhase(for: $0) ?? .idle }
        hooks.readHasLearnedMac = { [weak wol = c.wol] in wol?.pcHasLearnedMac(for: $0) ?? false }
    }
}

@MainActor
private func makeForgetSatelliteHook(_ c: DomainCoordinators) -> (@MainActor (String) -> Void) {
    let forgetCommon = makeForgetCommonHook(c)
    return { [weak binding = c.binding, weak routes = c.routes] id in
        binding?.forgetApply(on: id)
        forgetCommon(id)
        routes?.refresh()
    }
}

@MainActor
private func makeForgetMoonlightHook(_ c: DomainCoordinators) -> (@MainActor (String) -> Void) {
    let forgetCommon = makeForgetCommonHook(c)
    return { [weak binding = c.binding] id in
        binding?.forgetApply(on: id)
        forgetCommon(id)
    }
}

@MainActor
private func makeForgetCommonHook(_ c: DomainCoordinators) -> (@MainActor (String) -> Void) {
    let forgetModes = makeForgetModesHook(c)
    return { [weak settings = c.streamSettings, weak wol = c.wol] id in
        settings?.removeAllSettings(for: id)
        wol?.forgetPc(id)
        forgetModes(id)
    }
}

@MainActor
private func makeForgetModesHook(_ c: DomainCoordinators) -> (@MainActor (String) -> Void) {
    { [weak controlModes = c.controlModes, weak desktopInput = c.desktopInput] id in
        controlModes?.forgetPc(id)
        desktopInput?.clearExplicitSessionInputMode(for: id)
    }
}

@MainActor
private func makeAddressMigratedHook(_ c: DomainCoordinators) -> (@MainActor (String, String) -> Void) {
    { [weak wol = c.wol, weak settings = c.streamSettings, weak controlModes = c.controlModes] oldId, newId in
        wol?.migratePcId(from: oldId, to: newId)
        settings?.migratePcId(from: oldId, to: newId)
        controlModes?.migratePcId(from: oldId, to: newId)
    }
}

@MainActor
private func wirePairingAndCustom(_ c: DomainCoordinators) {
    c.addresses.onConnectionIdMigrated = makeAddressMigratedHook(c)
    c.pairing.wire { hooks in
        hooks.onMoonlightPaired = { [weak custom = c.custom] in custom?.handleMoonlightPaired(hostId: $0) }
        hooks.onSatellitePairingStarted = { [weak custom = c.custom] in custom?.handleSatellitePairingStarted(for: $0) }
        hooks.onPairingCancelled = { [weak custom = c.custom] in custom?.handlePairingCancelled(for: $0) }
    }
    c.moonlightHosts.wire { hooks in
        hooks.onPoolChanged = { [weak routes = c.routes, weak discovery = c.discovery, weak wol = c.wol] in
            routes?.wireMoonlightFeedback()
            routes?.refresh()
            discovery?.syncContinuousDiscovery()
            wol?.reconcileOnlineHosts()
        }
        hooks.onResolveLaunch = { [weak settings = c.streamSettings] hostId, appId in
            settings?.resolveMoonlightLaunchParameters(hostId: hostId, appId: appId) ?? (MoonlightStreamConfig(), false, false)
        }
        hooks.onClearLiveSessionOverrides = { [weak settings = c.streamSettings] in settings?.clearLiveSessionOverrides(for: $0) }
        hooks.onForgetHost = makeForgetMoonlightHook(c)
    }
    c.custom.wire { hooks in
        hooks.isOnSetupDestinationStep = { [weak setup = c.setup] in setup?.isOnDestinationStep ?? false }
        hooks.onAdvanceSetup = { [weak setup = c.setup] in setup?.advanceFromCustomConnection(id: $0, kind: $1) }
    }
}

@MainActor
private func wireBindingAndInventory(_ c: DomainCoordinators) {
    c.routes.wire { hooks in
        hooks.readOnScreenCapabilities = { [weak facts = c.surface.facts] in facts?.onScreenCapabilities }
        hooks.readForwardingFlags = { [weak inventory = c.inventory] in
            inventory?.forwardingFlags(slotId: $0) ?? ForwardingFlags()
        }
        hooks.onPushTrackpadPicks = { [weak inventory = c.inventory] in inventory?.pushTrackpadPicks() }
        hooks.onSyncOnScreenBattery = { [weak surface = c.surface] in surface?.syncOnScreenBattery() }
        hooks.onSyncDiscovery = { [weak discovery = c.discovery] in discovery?.syncContinuousDiscovery() }
    }
    c.binding.wire { hooks in
        hooks.readPairedFacts = { [weak connections = c.connections] in connections?.pairedFacts ?? [] }
        hooks.onRememberPhysical = { [weak inventory = c.inventory] in inventory?.rememberPhysicalControllerIfPresent($0) }
        hooks.onConnect = { [weak connections = c.connections] in connections?.connect($0) }
        hooks.onStopReaching = { [weak connections = c.connections] in connections?.stopReaching($0) }
        hooks.onClientChangedSync = { [weak connections = c.connections, weak custom = c.custom, weak surface = c.surface] in
            connections?.clearNoticesOfLiveRows()
            custom?.resolvePendingCustomSatellites()
            surface?.syncPlaySessionPointer()
            surface?.evaluatePlayLinkGuard()
        }
        hooks.onCheckSetupBluetooth = { [weak setup = c.setup] in setup?.checkBluetoothControllerAttached() }
    }
    c.bindingMemory.readControllerFacts = { [weak inventory = c.inventory] in inventory?.controllerFacts ?? [] }
    c.bindingMemory.readPairedFacts = { [weak connections = c.connections] in connections?.pairedFacts ?? [] }
    c.inventory.wire { hooks in
        hooks.readOnScreenFact = { [weak facts = c.surface.facts] in facts?.onScreenFact ?? [] }
        hooks.readPhoneSurfaces = { [weak facts = c.surface.facts] in facts?.phoneSurfaces(slotId: $0, capabilities: $1) ?? [] }
        hooks.readPhoneSurface = { [weak facts = c.surface.facts] in facts?.phoneSurface(on: $0) }
        hooks.readDestination = { [weak binding = c.binding] in binding?.destination(slotId: $0) }
        hooks.readStandingDestination = { [weak binding = c.binding] in binding?.standingDestination(slotId: $0) }
        hooks.readApplyFact = { [weak binding = c.binding] in binding?.applyFact }
        hooks.onUnbind = { [weak binding = c.binding] in binding?.unbind(slotId: $0) }
        hooks.onRefreshRouting = { [weak routes = c.routes] in routes?.refresh() }
    }
}

@MainActor
private func wireSurfaceAndSetup(_ c: DomainCoordinators) {
    c.surface.facts.readDestination = { [weak binding = c.binding] in binding?.destination(slotId: $0) }
    c.surface.facts.readMotionFact = { [weak inventory = c.inventory] in
        inventory?.motionFact(slotId: $0) ?? MotionFact(carries: false, status: nil)
    }
    c.surface.wire { hooks in
        hooks.readForwardingFlags = { [weak inventory = c.inventory] in
            inventory?.forwardingFlags(slotId: $0) ?? ForwardingFlags()
        }
        hooks.onSetControllerFeature = { [weak inventory = c.inventory] in
            inventory?.setControllerFeature(slotId: $0, $1, enabled: $2)
        }
        hooks.onReconnect = { [weak connections = c.connections] in connections?.reconnect($0) }
        hooks.onPushSlotFlags = { [weak routes = c.routes] in routes?.pushSlotFlags() }
        hooks.onSyncDiscovery = { [weak discovery = c.discovery] in discovery?.syncContinuousDiscovery() }
        hooks.onClosePicturePlay = { [weak orch = c.screenOrchestrator] in orch?.closePicturePlay() }
    }
    c.screenOrchestrator.wire(
        readAttemptNotice: { [weak connections = c.connections] in connections?.attemptNotices.state[$0] },
        onClosePlay: { [weak surface = c.surface] in surface?.closePlay() }
    )
    c.controlModes.readPlatformFamily = { [weak surface = c.surface] in surface?.platformFamily ?? .iPhone }
    c.controlModes.onBind = { [weak binding = c.binding] in binding?.bind(slotId: $0, to: $1) }
    c.setup.wire { hooks in
        hooks.onSyncDiscovery = { [weak discovery = c.discovery] in discovery?.syncContinuousDiscovery() }
        hooks.onAdoptOnScreen = { [weak surface = c.surface] in surface?.adoptOnScreen($0) }
        hooks.onSetEmulatedType = { [weak inventory = c.inventory] in inventory?.setEmulatedType(slotId: $0, $1) }
        hooks.onBind = { [weak binding = c.binding] in binding?.bind(slotId: $0, to: $1) }
        hooks.onCustomHostResolvedId = { [weak custom = c.custom] in custom?.resolvedCustomHostId }
        hooks.onClearPendingCustomSetup = { [weak custom = c.custom] in custom?.clearPendingSetupTracking() }
    }
}

@MainActor
private func wireScreenAndLifecycle(
    _ c: DomainCoordinators,
    network: NetworkStack,
    screen: ScreenSessionManager,
    playOverlay: PlayOverlayController
) {
    c.diagnostics.readControllerFacts = { [weak inventory = c.inventory] in inventory?.controllerFacts ?? [] }
    c.lifecycle.wire { hooks in
        hooks.readPlayScreenActive = { [weak surface = c.surface] in surface?.isPlayOpen ?? false }
        hooks.onClearAddedByAddressNotice = { [weak custom = c.custom] in custom?.clearAddedByAddressNotice() }
        hooks.onCancelCustomConnection = { [weak custom = c.custom] in custom?.cancelCustomConnection() }
        hooks.onNoteOverlayInteraction = { [weak playOverlay] in playOverlay?.noteInteraction() }
        hooks.onClearTransientOverlayHolds = { [weak playOverlay] in playOverlay?.clearTransientHolds() }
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
    playOverlay.bindActivePicture { [weak streamSettings = c.streamSettings] in
        streamSettings?.activePictureStreamPcId != nil
    }
}
