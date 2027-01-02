// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Bundled Layer-3 coordinators and shared leaf stores owned by `AppContainer`
/// so `AppContainer` remains a slim non-`@Observable` composition root (`<= 14` props).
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
    let moonlightHosts: MoonlightHostCoordinator
    let custom: CustomConnectionCoordinator
    let addresses: ConnectionAddressEditor
    let routes: PadRoutingCoordinator
    let binding: BindingApplyCoordinator
    let bindingMemory: BindingMemoryCoordinator
    let inventory: ControllerInventoryCoordinator
    let desktopInput: PlayDesktopInputCoordinator
    let surface: PlaySurfaceCoordinator
    let controlModes: PlayControlModeCoordinator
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
    let streamSettings: StreamSettingsStores
    let padArrange: PadArrangeStore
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
    let moonlightHosts: MoonlightHostCoordinator
    let custom: CustomConnectionCoordinator
    let addresses: ConnectionAddressEditor
    let routes: PadRoutingCoordinator
    let binding: BindingApplyCoordinator
    let desktopInput: PlayDesktopInputCoordinator
}

@MainActor
private func makeCoreCoordinators(_ inputs: CoreContainerInputs) -> CoreCoordinatorSet {
    let streamSettings = makeStreamSettingsCoordinator(inputs)
    let library = GameLibraryCoordinator(screen: inputs.screen, network: inputs.network)
    let discovery = DiscoveryCoordinator(onboarding: inputs.onboarding, localNetwork: inputs.localNetwork, network: inputs.network)
    let connections = ConnectionsCoordinator(network: inputs.network, onboarding: inputs.onboarding, screen: inputs.screen)
    let pairing = PairingCoordinator(network: inputs.network, device: inputs.device)
    let routes = PadRoutingCoordinator(pads: inputs.pads, network: inputs.network)
    let binding = BindingApplyCoordinator(
        pads: inputs.pads,
        network: inputs.network,
        routes: routes,
        applyBudgetTicker: inputs.seams.applyBudgetTicker
    )
    return CoreCoordinatorSet(
        streamSettings: streamSettings,
        library: library,
        wol: makeWakeCoordinator(inputs),
        discovery: discovery,
        connections: connections,
        pairing: pairing,
        moonlightHosts: MoonlightHostCoordinator(network: inputs.network, screen: inputs.screen, pairing: pairing, routes: routes),
        custom: makeCustomConnectionCoordinator(inputs, connections: connections, pairing: pairing),
        addresses: makeAddressEditor(inputs, connections: connections, routes: routes),
        routes: routes,
        binding: binding,
        desktopInput: makeDesktopInputCoordinator(inputs)
    )
}

@MainActor
func buildDomainCoordinators(_ inputs: CoreContainerInputs) -> DomainCoordinators {
    let seams = inputs.seams
    seams.reachability.start()
    let core = makeCoreCoordinators(inputs)
    let controlModes = PlayControlModeCoordinator(pads: inputs.pads, hub: inputs.network.hub, padArrange: inputs.padArrange)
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
        moonlightHosts: core.moonlightHosts,
        custom: core.custom,
        addresses: core.addresses,
        routes: core.routes,
        binding: core.binding,
        bindingMemory: BindingMemoryCoordinator(pads: inputs.pads, network: inputs.network, binding: core.binding),
        inventory: makeInventoryCoordinator(inputs),
        desktopInput: core.desktopInput,
        surface: makePlaySurfaceCoordinator(inputs),
        controlModes: controlModes,
        screenOrchestrator: makePlayScreenOrchestrator(inputs, core: core, controlModes: controlModes),
        setup: makeSetupCoordinator(inputs),
        diagnostics: makeDiagnosticsCoordinator(inputs),
        supportTips: tips,
        lifecycle: lifecycle
    )
}

@MainActor
private func makeWakeCoordinator(_ inputs: CoreContainerInputs) -> WakeOnLanCoordinator {
    WakeOnLanCoordinator(
        network: inputs.network,
        quickSettings: inputs.streamSettings.perPc,
        wakeSender: inputs.seams.wakeSender,
        ticker: inputs.seams.makeTicker(),
        now: inputs.seams.now
    )
}

@MainActor
private func makeCustomConnectionCoordinator(
    _ inputs: CoreContainerInputs,
    connections: ConnectionsCoordinator,
    pairing: PairingCoordinator
) -> CustomConnectionCoordinator {
    CustomConnectionCoordinator(
        network: inputs.network,
        connections: connections,
        pairing: pairing,
        probe: inputs.network.hostAutoProbe
    )
}

@MainActor
private func makeAddressEditor(
    _ inputs: CoreContainerInputs,
    connections: ConnectionsCoordinator,
    routes: PadRoutingCoordinator
) -> ConnectionAddressEditor {
    ConnectionAddressEditor(
        network: inputs.network,
        pads: inputs.pads,
        connections: connections,
        routes: routes,
        pasteboard: inputs.seams.pasteboard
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
    StreamSettingsCoordinator(
        layers: StreamSettingsLayers(stores: inputs.streamSettings),
        screen: inputs.screen,
        network: inputs.network,
        hardwareCaps: inputs.seams.hardwareCaps,
        audioOutput: inputs.seams.audioOutput,
        debounceTicker: inputs.seams.streamDebounceTicker
    )
}

@MainActor
private func makePlaySurfaceCoordinator(_ inputs: CoreContainerInputs) -> PlaySurfaceCoordinator {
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
    let dependencies = PlaySurfaceCoordinator.Dependencies(
        onScreen: onScreen,
        onScreenBattery: battery,
        padArrange: inputs.padArrange,
        pads: inputs.pads,
        network: inputs.network,
        screen: inputs.screen
    )
    return PlaySurfaceCoordinator(dependencies: dependencies, playGraceTicker: inputs.seams.playGraceTicker)
}

@MainActor
private func makePlayScreenOrchestrator(
    _ inputs: CoreContainerInputs,
    core: CoreCoordinatorSet,
    controlModes: PlayControlModeCoordinator
) -> PlayScreenOrchestrator {
    let dependencies = PlayScreenOrchestrator.Dependencies(
        network: inputs.network,
        screen: inputs.screen,
        playOverlay: inputs.playOverlay,
        streaming: inputs.streaming,
        streamSettings: core.streamSettings,
        library: core.library,
        desktopInput: core.desktopInput
    )
    let audio = PlayAudioCoordinator(network: inputs.network, screen: inputs.screen, playOverlay: inputs.playOverlay)
    return PlayScreenOrchestrator(dependencies: dependencies, audio: audio, controlModes: controlModes)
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
