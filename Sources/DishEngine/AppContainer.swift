// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Headless non-`@Observable` DI composition root (`ERR-R4-17`) owning the engine
/// stores, all Layer-3 domain coordinators, and the 6 narrow `@Observable` Layer-4
/// UI stores injected into SwiftUI scenes via `.dishStores(container)`.
@MainActor
package final class AppContainer {
    package let onboarding: OnboardingPreferenceStore
    package let pads: ControllerStack
    package let network: NetworkStack
    package let screen: ScreenSessionManager
    package let playOverlay: PlayOverlayController

    package let playStore: PlaySessionStore
    package let connectionsStore: ConnectionsStore
    package let controllersStore: ControllersStore
    package let libraryStore: LibraryStore
    package let settingsStore: SettingsStore
    package let diagnosticsStore: DiagnosticsStore

    let coordinators: DomainCoordinators

    package init(
        onboarding: OnboardingPreferenceStore,
        appearance: AppearancePreferenceStore,
        device: DevicePreferenceStore,
        streaming: StreamingPreferenceStore,
        streamSettings: StreamSettingsStores,
        padArrange: PadArrangeStore,
        clock: ClockSource,
        localNetwork: any LocalNetworkAccess,
        pads: ControllerStack,
        network: NetworkStack,
        tips: any TipStore,
        motionSensor: any MotionSensor,
        resendTicker: any Ticker,
        controllerDb: ControllerDbStore,
        seams: AppContainerSeams = AppContainerSeams()
    ) {
        self.onboarding = onboarding
        self.pads = pads
        self.network = network
        let hostBridge = ContainerScreenHostBridge()
        let screenMgr = Self.makeScreen(wifi: network.wifi, hostBridge: hostBridge, seams: seams)
        let overlay = PlayOverlayController(ticker: seams.overlayTicker)
        screen = screenMgr
        playOverlay = overlay

        let inputs = CoreContainerInputs(
            onboarding: onboarding,
            appearance: appearance,
            device: device,
            streaming: streaming,
            streamSettings: streamSettings,
            padArrange: padArrange,
            clock: clock,
            localNetwork: localNetwork,
            pads: pads,
            network: network,
            tips: tips,
            motionSensor: motionSensor,
            resendTicker: resendTicker,
            controllerDb: controllerDb,
            screen: screenMgr,
            playOverlay: overlay,
            diagnosticsLog: DiagnosticsLogStore(),
            seams: seams
        )
        let coords = buildDomainCoordinators(inputs)
        coordinators = coords
        let uiStores = Self.makeUIStores(coords: coords, inputs: inputs)
        playStore = uiStores.play
        connectionsStore = uiStores.connections
        controllersStore = uiStores.controllers
        libraryStore = uiStores.library
        settingsStore = uiStores.settings
        diagnosticsStore = uiStores.diagnostics
        hostBridge.owner = self
        wireDomainCoordinators(coords, network: network, screen: screenMgr, playOverlay: overlay)
        startCoordinators(controllerDb: controllerDb)
    }

    private static func makeScreen(
        wifi: WifiConnectionManager,
        hostBridge: ContainerScreenHostBridge,
        seams: AppContainerSeams
    ) -> ScreenSessionManager {
        ScreenSessionManager(
            wifi: wifi,
            hostBridge: hostBridge,
            nowPlaying: seams.nowPlaying,
            audioOutput: seams.audioOutput,
            hardwareCaps: seams.hardwareCaps,
            makeTicker: seams.makeTicker
        )
    }

    private struct UIStores {
        let play: PlaySessionStore
        let connections: ConnectionsStore
        let controllers: ControllersStore
        let library: LibraryStore
        let settings: SettingsStore
        let diagnostics: DiagnosticsStore
    }

    private static func makeUIStores(coords: DomainCoordinators, inputs: CoreContainerInputs) -> UIStores {
        UIStores(
            play: PlaySessionStore(
                screen: inputs.screen,
                playOverlay: inputs.playOverlay,
                surface: coords.surface,
                orchestrator: coords.screenOrchestrator,
                controlModes: coords.controlModes,
                desktopInput: coords.desktopInput,
                streamSettings: coords.streamSettings,
                lifecycle: coords.lifecycle
            ),
            connections: ConnectionsStore(
                connections: coords.connections,
                discovery: coords.discovery,
                pairing: coords.pairing,
                moonlightHosts: coords.moonlightHosts,
                custom: coords.custom,
                addresses: coords.addresses,
                wol: coords.wol,
                lifecycle: coords.lifecycle,
                onboarding: inputs.onboarding,
                localNetwork: inputs.localNetwork
            ),
            controllers: ControllersStore(
                inventory: coords.inventory,
                binding: coords.binding,
                bindingMemory: coords.bindingMemory,
                setupCoordinator: coords.setup,
                surface: coords.surface
            ),
            library: LibraryStore(library: coords.library, streamSettings: coords.streamSettings),
            settings: SettingsStore(
                lifecycle: coords.lifecycle,
                supportTips: coords.supportTips,
                streamSettings: coords.streamSettings,
                diagnostics: coords.diagnostics,
                surface: coords.surface,
                screen: inputs.screen
            ),
            diagnostics: DiagnosticsStore(diagnostics: coords.diagnostics, lifecycle: coords.lifecycle)
        )
    }

    private func startCoordinators(controllerDb: ControllerDbStore) {
        DishSignpost.interval("AppContainer.startCoordinators") {
            let c = coordinators
            c.inventory.applyStoredDeadzones()
            pads.source.processor.setDeadzones(deviceId: onScreenSlotId, GamepadInputProcessor.Deadzones())
            c.connections.wireNetwork()
            c.binding.followAttachedPads()
            c.connections.followReaching()
            c.diagnostics.wireDiagnostics()
            c.moonlightHosts.wireMoonlight()
            c.discovery.observeDiscoveryGate()
            c.bindingMemory.observeBindingMemory()
            c.bindingMemory.restoreStandingBindings()
            c.lifecycle.observeLowPower()
            c.inventory.resumeSteamControllers()
            c.surface.syncOnScreenBattery()
            controllerDb.resume()
        }
    }

    private static let moonlightIdentityQueue = DispatchQueue(
        label: "com.tinkernorth.dish.moonlight-identity",
        qos: .utility
    )
}

package extension AppContainer {
    convenience init(
        defaults: UserDefaults,
        clock: ClockSource = ClockSource(ticker: TimerTicker(), now: Date.init),
        localNetwork: (any LocalNetworkAccess)? = nil,
        keyStore: any KeyStore = KeychainKeyStore(),
        pins: CertPins = CertPins.defaultPins(),
        networkOptions: NetworkStack.Options = .live,
        tips: any TipStore = StoreKitTipStore(),
        controllerSource: (any ControllerSource)? = nil,
        motionSensor: any MotionSensor = defaultMotionSensor(),
        resendTicker: any Ticker = TimerTicker(),
        deviceKind: DeviceKind = .phone,
        steamRadio: @escaping SteamRadioFactory = { CoreBluetoothRadio(events: $0, queue: $1) },
        steamClock: (any SteamClock)? = nil,
        controllerDbGateway: any ControllerDbGateway = OfflineControllerDbGateway(),
        controllerDbCache: ControllerDbCache? = nil,
        controllerDbTicker: any Ticker = TimerTicker(),
        seams: AppContainerSeams = AppContainerSeams()
    ) {
        let device = DevicePreferenceStore(defaults: defaults)
        let deviceName = { @MainActor in wireDeviceName(device.state, on: deviceKind) }
        let network = NetworkStack(
            defaults: defaults,
            keyStore: keyStore,
            pins: pins,
            options: networkOptions,
            makeTicker: seams.makeTicker,
            deviceName: deviceName
        )
        let source = controllerSource ?? GameControllerInput(batteryTicker: TimerTicker(), deviceBattery: seams.deviceBattery)
        let steam = SteamBluetoothPads(
            processor: source.processor,
            feedback: source.feedback,
            makeRadio: steamRadio,
            clock: steamClock,
            batteryTicker: TimerTicker(),
            deviceBattery: seams.deviceBattery
        )
        let db = ControllerDbStore(
            cache: controllerDbCache ?? ControllerDbCache(directory: privateControllerDbFolder()),
            gateway: controllerDbGateway,
            preferences: ControllerDbPreferenceStore(defaults: defaults),
            ticker: controllerDbTicker
        )
        self.init(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: device,
            streaming: StreamingPreferenceStore(defaults: defaults),
            streamSettings: StreamSettingsStores(defaults: defaults),
            padArrange: PadArrangeStore(defaults: defaults),
            clock: clock,
            localNetwork: localNetwork ?? BonjourLocalNetworkAccess(wifi: network.wifi),
            pads: ControllerStack(source: source, defaults: defaults, steam: steam),
            network: network,
            tips: tips,
            motionSensor: motionSensor,
            resendTicker: resendTicker,
            controllerDb: db,
            seams: seams
        )
        Self.mintMoonlightIdentity(into: network)
    }

    var onHostForgotten: (@MainActor (String) -> Void)? {
        get { coordinators.connections.onHostForgotten }
        set { coordinators.connections.onHostForgotten = newValue }
    }

    func enteredInactive() {
        coordinators.lifecycle.enteredInactive()
    }

    func enteredBackground(onNetworkDone: (@MainActor () -> Void)? = nil) {
        coordinators.lifecycle.enteredBackground(onNetworkDone: onNetworkDone)
    }

    func enteredForeground() {
        coordinators.lifecycle.enteredForeground()
    }

    /// Stops all live timers, continuous LAN discovery, input hooks, and watches
    /// so `AppContainer` and its coordinators deallocate cleanly with zero leaks.
    func shutdown() {
        coordinators.streamSettings.cancelDebouncedQuickSettings()
        coordinators.binding.cancelApplyWatch()
        coordinators.custom.cancelCustomConnection()
        coordinators.surface.closePlay()
        coordinators.desktopInput.stopHardwareKeyboardMouse()
        playOverlay.resetForSessionEnd()
        coordinators.lifecycle.shutdown()
    }

    private static func mintMoonlightIdentity(into network: NetworkStack) {
        guard let gateway = network.moonlightGateway else { return }
        let manager = network.moonlight
        moonlightIdentityQueue.async { [weak manager, weak gateway] in
            guard manager != nil, gateway != nil,
                  let identity = MoonlightIdentityStore.loadOrCreate(),
                  let liveManager = manager, let liveGateway = gateway else { return }
            Task { @MainActor in
                liveManager.adoptIdentity(identity)
                liveGateway.adoptIdentity(identity)
            }
        }
    }
}

package func defaultDiagnosticsFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("Diagnostics", isDirectory: true)
}

func privateControllerDbFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("controllers-\(UUID().uuidString)", isDirectory: true)
}
