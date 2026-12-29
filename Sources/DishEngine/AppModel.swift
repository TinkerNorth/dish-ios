// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// The composition root: it holds every store and seam and vends the facts
/// the shell draws. Intents live in extensions by topic and are the only
/// thing a view calls. The controllers come from the GameController bridge
/// and, once the person opts in, the Steam Controllers over Bluetooth; the
/// PCs and the session from the satellite pool.
@MainActor
@Observable
package final class AppModel {
    package let onboarding: OnboardingPreferenceStore
    let appearance: AppearancePreferenceStore
    let device: DevicePreferenceStore
    let streaming: StreamingPreferenceStore
    let clock: ClockSource
    package let localNetwork: any LocalNetworkAccess
    /// The pads iOS sees and their stores.
    package let pads: ControllerStack
    /// The satellite pool and the bindings.
    package let network: NetworkStack
    /// Protocol 6 screen & sound sessions, media clients, and Now Playing.
    package let screen: ScreenSessionManager
    /// Sibling Play command overlay controller shared by Satellite and Moonlight.
    package let playOverlay: PlayOverlayController
    /// The App Store, for Support Dish.
    let tips: any TipStore
    /// What the Diagnostics page reads, re-read once a second while it shows.
    package let diagnostics: DiagnosticsSource
    /// The flight recorder's lines.
    package let diagnosticsLog: DiagnosticsLogStore
    /// The Diagnostics bench: the tests under way and the answers.
    let bench: BenchStore
    /// Whether the phone has the Taptic Engine the on-screen controller's
    /// rumble plays on.
    let phoneHaptics: Bool
    /// Feeds the flight recorder from the rows and the controllers.
    @ObservationIgnored let recorder: DiagnosticsRecorder
    /// The clipboard, the scene's to fill.
    let pasteboard: any Pasteboard
    /// The controller database in force and its check against the website.
    package let controllerDb: ControllerDbStore
    /// The app and the device, as the scene read them.
    let identity: DeviceIdentity
    /// The person's mail app, the scene's to fill.
    let mailer: any DiagnosticsMailer
    /// Where a diagnostics bundle is written before it is attached.
    let diagnosticsFolder: URL
    /// The device's battery and conditions, as the support file tells them.
    let deviceBattery: any DeviceBattery
    let deviceConditions: any DeviceConditions
    /// The support report being prepared, previewed or handed to the mail app.
    let reportSource = StateSource<ReportPreparation>(initial: .idle)
    /// The port this device hosts a wired pad through, as the scene read it.
    let devicePort: DevicePort
    let setupSource = StateSource<SetupState?>(initial: nil)
    let supportSource = StateSource<SupportFacts>(initial: .initial)
    /// The on-screen controller's slot: its touches, its resend loop, its motion.
    package let onScreen: OnScreenPad
    let onScreenBattery: DeviceBatteryCadence
    /// The play screen on display; nil while none is.
    let playSource = StateSource<PlayScreen?>(initial: nil)
    /// The slot the phone's touchpad or mouse screen serves: the on-screen
    /// controller, or a pad the phone was aimed at before the screen opened.
    var playTarget = onScreenSlotId
    /// Protocol 5 session-scoped pointer connection id (non-nil when Mouse is
    /// aimed directly at a PC with zero bound controllers).
    var playPointerConnectionId: String?
    /// True once the 5 s disconnect grace expires while a play cover is active.
    let playLinkLost = StateSource<Bool>(initial: false)
    @ObservationIgnored var playGraceTask: Task<Void, Never>?
    /// On-screen PadArrange layouts and skin override (D-73).
    package let padArrange: PadArrangeStore
    /// Tier 1 Global Stream Defaults (`D-103`, all knobs default to `Auto`).
    package let globalStreamSettings: GlobalStreamSettingsStore
    /// Tier 2 Per-PC sparse Stream Quick Settings & quiet protocol override (`D-98`, `D-101`, `D-103`).
    package let quickSettings: StreamQuickSettingsStore
    /// Tier 3 Per-Game sparse overrides keyed by `(pcId, appId)` (`D-103`).
    package let perGameStreamSettings: PerGameStreamSettingsStore
    /// Tier 4 ephemeral live-session overrides keyed by `pcId` (`This session`, `D-103`).
    let liveSessionStreamOverrides = StateSource<[String: SparseStreamSettings]>(initial: [:])
    /// Hardware keyboard (`GCKeyboard`) & iPadOS mouse (`GCMouse`) bridge (D-99).
    @ObservationIgnored package let hardwareInput = HardwareKeyboardMouseInput()
    /// Zero-Hz-idle tvOS Desktop Mode virtual mouse driver (`D-99`, `arch/03`).
    @ObservationIgnored package let desktopVirtualMouse: DesktopVirtualMouseDriver
    /// Optional tvOS hook invoked when virtual mouse `Y` button toggles keyboard.
    @ObservationIgnored package var onDesktopVirtualMouseToggleKeyboard: (@MainActor () -> Void)?
    /// Current Apple form-factor family (`D-113`, `LH-XPLAT-11`).
    @ObservationIgnored package internal(set) var platformFamily: DishPlatformFamily = {
        #if os(tvOS)
        .tvOS
        #else
        .iPhone
        #endif
    }()

    /// True while tvOS shell/overlay/modal owns Focus Engine (`LH-XPLAT-10`).
    @ObservationIgnored var tvOverlayOrShellFocused = true
    /// Per-PC cached `DesktopInputTarget` preserving Moonlight multi-button state.
    @ObservationIgnored var desktopTargetsByPc: [String: DesktopInputTarget] = [:]
    /// Per-PC Game Mode vs Desktop Mode state (D-99).
    let sessionInputModes = StateSource<[String: SessionInputMode]>(initial: [:])
    /// Per-session `(pcId, appId)` touch control-mode overrides cleared when the picture ends.
    let sessionControlModes = StateSource<[String: PlayControlMode]>(initial: [:])
    /// Active touch pointer style in Desktop Mode (Trackpad vs Direct touch, D-99).
    let desktopTouchStyleSource = StateSource<DesktopTouchStyle>(initial: .trackpad)
    /// PCs currently in the 35 s Wake-on-LAN / Wake-and-Play window (D-101).
    let wakingPcIdsSource = StateSource<Set<String>>(initial: [])
    /// Independent per-PC client-side local audio mute state (`D-105`, zero server round-trip).
    let localAudioMutedByPc = StateSource<[String: Bool]>(initial: [:])
    /// Optional scene hook invoked whenever a paired PC is forgotten (used to evict disk artwork).
    @ObservationIgnored package var onHostForgotten: (@MainActor (String) -> Void)?
    /// Device network path monitor (Wi-Fi / cellular / offline).
    package let reachability: any NetworkReachability
    /// The low-power countdown while a session streams.
    package let lowPower: LowPowerWatch
    /// Burn-in-safe OLED dim Halton(2, 3) drift and 10 s wake-hint fade watch.
    package let dimDrift: DimDriftWatch
    /// Whether the shell could raise the dim now: the tabs are on screen,
    /// with no cover or sheet over them.
    let dimAllowed = StateSource<Bool>(initial: false)
    /// Each pad's route, from the bindings and the live clients.
    @ObservationIgnored let routing = InputRouting()
    /// The satellites' return paths to the pads bound on them.
    @ObservationIgnored let returnPaths: ReturnPathRouter
    /// The Moonlight hosts' feedback onto the pads bound to them.
    @ObservationIgnored let moonlightFeedback: MoonlightFeedbackRouter
    /// What each Moonlight host was last asked to carry, so an unrelated
    /// change converges nothing.
    @ObservationIgnored var lastDesired: [String: [MoonlightPadRequest]] = [:]
    /// The satellite whose pairing card is open.
    package internal(set) var pairingTarget: DiscoveredServer?
    /// The Moonlight host whose pairing sheet is open.
    package internal(set) var moonlightPairingTargetId: String?
    /// Why the open Moonlight pairing sheet failed, cleared on retry or cancel.
    package internal(set) var moonlightPairingFailure: MoonlightPairingFailure?
    /// The Moonlight host that minted a PIN for the person to type into it;
    /// the hosts page shows the card in its row.
    package internal(set) var moonlightPin: MoonlightPinPrompt?
    /// The last thing a Moonlight host had to say; the hosts page words it.
    package internal(set) var lastMoonlightEvent: MoonlightConnectionEvent?
    /// Why the last attempt the person made on each PC failed, by its id,
    /// kept until the next attempt or until the PC is up.
    let attemptNotices = StateSource<[String: ConnectionFailure]>(initial: [:])
    /// The PCs the person is reaching for right now, by id, pruned as their
    /// links settle; a silent retry is never one of them.
    let reaching = StateSource<Set<String>>(initial: [])
    /// The one bind in flight and where it stands.
    package internal(set) var bindingProgress = ApplyProgress.idle
    /// The pad and the PC of the last bind asked for; the apply fact names them.
    var applyTarget: ApplyTarget?
    @ObservationIgnored var applyWatch: ApplyWatch?
    @ObservationIgnored var applyRollback: ApplyRollback?
    @ObservationIgnored var pendingApplyRollback: ApplyRollback?
    /// The PC the person typed by its address this run.
    package internal(set) var addedByAddress: DiscoveredServer?
    /// One-shot Path A PIN carried from `dish://pair-relay` once the user confirms Connect (`DRIFT-052`).
    @ObservationIgnored var pendingRelayPin: String?
    var pendingCustomSatelliteId: String?
    package internal(set) var customSatelliteCompleted = false
    /// The Moonlight host address submitted from the Custom connection sheet.
    package internal(set) var customMoonlightAddress: String?
    package internal(set) var customMoonlightHostId: String?
    package internal(set) var addingCustomMoonlight = false
    package internal(set) var customMoonlightErrorAddress: String?
    package internal(set) var customMoonlightCompleted = false
    @ObservationIgnored var customMoonlightTask: Task<Void, Never>?
    var pendingSetupCustomConnectionId: String?
    var pendingSetupCustomMoonlight = false
    var setupBluetoothBaselineIds: Set<String>?
    /// Foreground lifecycle + visible discovery screens and active covers for D-83 continuous discovery.
    package internal(set) var isSceneActive = false
    package internal(set) var isPlayCoverActive = false
    package internal(set) var isDimCoverActive = false
    var visiblePages: Set<ShownPage> = []

    package init(
        onboarding: OnboardingPreferenceStore,
        appearance: AppearancePreferenceStore,
        device: DevicePreferenceStore,
        streaming: StreamingPreferenceStore,
        clock: ClockSource,
        localNetwork: any LocalNetworkAccess,
        pads: ControllerStack,
        network: NetworkStack,
        tips: any TipStore,
        motionSensor: any MotionSensor,
        resendTicker: any Ticker,
        diagnostics: DiagnosticsSource = DiagnosticsSource(ticker: TimerTicker()),
        pasteboard: any Pasteboard = InertPasteboard(),
        devicePort: DevicePort = .usbC,
        lowPowerTicker: any Ticker = TimerTicker(),
        dimDriftTicker: any Ticker = TimerTicker(),
        reachability: any NetworkReachability = InertNetworkReachability(),
        padArrange: PadArrangeStore = PadArrangeStore(),
        globalStreamSettings: GlobalStreamSettingsStore? = nil,
        quickSettings: StreamQuickSettingsStore? = nil,
        perGameStreamSettings: PerGameStreamSettingsStore? = nil,
        deviceBattery: any DeviceBattery = InertDeviceBattery(),
        batteryTicker: any Ticker = TimerTicker(),
        controllerDb: ControllerDbStore,
        identity: DeviceIdentity = .unknown,
        mailer: any DiagnosticsMailer = InertDiagnosticsMailer(),
        diagnosticsFolder: URL = defaultDiagnosticsFolder(),
        deviceConditions: any DeviceConditions = InertDeviceConditions(),
        benchTicker: any Ticker = TimerTicker(mode: .common),
        benchClock: any BenchClock = SystemBenchClock(),
        phoneHaptics: Bool = phoneHasHaptics(),
        nowPlaying: any NowPlayingControlling = InertNowPlayingController()
    ) {
        self.onboarding = onboarding
        self.appearance = appearance
        self.device = device
        self.streaming = streaming
        self.clock = clock
        self.localNetwork = localNetwork
        self.pads = pads
        self.network = network
        screen = ScreenSessionManager(wifi: network.wifi, hostBridge: AppModelScreenHostBridge(), nowPlaying: nowPlaying)
        playOverlay = PlayOverlayController()
        self.tips = tips
        self.diagnostics = diagnostics
        self.pasteboard = pasteboard
        self.devicePort = devicePort
        self.controllerDb = controllerDb
        self.identity = identity
        self.mailer = mailer
        self.diagnosticsFolder = diagnosticsFolder
        self.deviceBattery = deviceBattery
        self.deviceConditions = deviceConditions
        self.phoneHaptics = phoneHaptics
        bench = BenchStore(feedback: pads.source.feedback, processor: pads.source.processor, ticker: benchTicker, clock: benchClock)
        lowPower = LowPowerWatch(ticker: lowPowerTicker)
        dimDrift = DimDriftWatch(ticker: dimDriftTicker)
        self.reachability = reachability
        self.padArrange = padArrange
        let ephemeralDefaults = UserDefaults(suiteName: "dish.streamsettings.ephemeral") ?? UserDefaults()
        self.globalStreamSettings = globalStreamSettings ?? GlobalStreamSettingsStore(defaults: ephemeralDefaults)
        self.quickSettings = quickSettings ?? StreamQuickSettingsStore(defaults: ephemeralDefaults)
        self.perGameStreamSettings = perGameStreamSettings ?? PerGameStreamSettingsStore(defaults: ephemeralDefaults)
        reachability.start()
        let log = DiagnosticsLogStore()
        diagnosticsLog = log
        recorder = DiagnosticsRecorder(store: log)
        returnPaths = ReturnPathRouter(feedback: pads.source.feedback)
        moonlightFeedback = MoonlightFeedbackRouter(feedback: pads.source.feedback)
        onScreen = OnScreenPad(feed: pads.source.processor.feed(for: onScreenSlotId), ticker: resendTicker, sensor: motionSensor)
        onScreenBattery = DeviceBatteryCadence(ticker: batteryTicker, device: deviceBattery, processor: pads.source.processor)
        desktopVirtualMouse = DesktopVirtualMouseDriver(processor: pads.source.processor)
        wireStartup()
    }

    private func wireStartup() {
        DishSignpost.interval("AppModel.wireStartup") {
            applyStoredDeadzones()
            pads.source.processor.setDeadzones(deviceId: onScreenSlotId, GamepadInputProcessor.Deadzones())
            wireDesktopVirtualMouse()
            wireNetwork()
            wireScreen()
            followReaching()
            wireDiagnostics()
            wireMoonlight()
            observeDiscoveryGate()
            observeBindingMemory()
            restoreStandingBindings()
            observeLowPower()
            resumeSteamControllers()
            syncOnScreenBattery()
            controllerDb.resume()
        }
    }

    /// Dedicated serial queue for blocking RSA-2048 Keychain identity creation so
    /// synchronous `SecKeyCreateRandomKey` never blocks Swift Concurrency's
    /// cooperative thread pool or starves `.utility` / teardown tasks.
    private static let moonlightIdentityQueue = DispatchQueue(
        label: "com.tinkernorth.dish.moonlight-identity",
        qos: .utility
    )
}

extension AppModel {
    /// Every store over the same defaults, the wall clock, the pads iOS
    /// sees and the Steam Controllers over Bluetooth (each weighed against
    /// the device's battery the scene hands in; the Bluetooth radio made only
    /// once the person opts in), the satellite pool with its keys in the
    /// Keychain, the Bonjour scan as the Local Network seam, the App Store,
    /// the phone's sensors, and the controller database over the gateway
    /// and the cache the scene hands in; with none, it never leaves the
    /// device and caches in a folder of its own.
    package convenience init(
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
        diagnostics: DiagnosticsSource = DiagnosticsSource(ticker: TimerTicker()),
        pasteboard: any Pasteboard = InertPasteboard(),
        deviceBattery: any DeviceBattery = InertDeviceBattery(),
        batteryTicker: any Ticker = TimerTicker(),
        deviceKind: DeviceKind = .phone,
        devicePort: DevicePort = .usbC,
        lowPowerTicker: any Ticker = TimerTicker(),
        dimDriftTicker: any Ticker = TimerTicker(),
        reachability: any NetworkReachability = InertNetworkReachability(),
        steamRadio: @escaping SteamRadioFactory = { CoreBluetoothRadio(events: $0, queue: $1) },
        steamClock: (any SteamClock)? = nil,
        controllerDbGateway: any ControllerDbGateway = OfflineControllerDbGateway(),
        controllerDbCache: ControllerDbCache? = nil,
        controllerDbTicker: any Ticker = TimerTicker(),
        identity: DeviceIdentity = .unknown,
        mailer: any DiagnosticsMailer = InertDiagnosticsMailer(),
        deviceConditions: any DeviceConditions = InertDeviceConditions(),
        benchTicker: any Ticker = TimerTicker(mode: .common),
        benchClock: any BenchClock = SystemBenchClock(),
        phoneHaptics: Bool = phoneHasHaptics(),
        nowPlaying: any NowPlayingControlling = InertNowPlayingController()
    ) {
        let device = DevicePreferenceStore(defaults: defaults)
        let network = NetworkStack(defaults: defaults, keyStore: keyStore, pins: pins, options: networkOptions) {
            wireDeviceName(device.state, on: deviceKind)
        }
        let source = controllerSource ?? GameControllerInput(deviceBattery: deviceBattery)
        let steam = Self.makeSteamPads(source: source, radio: steamRadio, clock: steamClock, deviceBattery: deviceBattery)
        self.init(
            onboarding: OnboardingPreferenceStore(defaults: defaults),
            appearance: AppearancePreferenceStore(defaults: defaults),
            device: device,
            streaming: StreamingPreferenceStore(defaults: defaults),
            clock: clock,
            localNetwork: localNetwork ?? BonjourLocalNetworkAccess(wifi: network.wifi),
            pads: ControllerStack(source: source, defaults: defaults, steam: steam),
            network: network,
            tips: tips,
            motionSensor: motionSensor,
            resendTicker: resendTicker,
            diagnostics: diagnostics,
            pasteboard: pasteboard,
            devicePort: devicePort,
            lowPowerTicker: lowPowerTicker,
            dimDriftTicker: dimDriftTicker,
            reachability: reachability,
            padArrange: PadArrangeStore(defaults: defaults),
            globalStreamSettings: GlobalStreamSettingsStore(defaults: defaults),
            quickSettings: StreamQuickSettingsStore(defaults: defaults),
            perGameStreamSettings: PerGameStreamSettingsStore(defaults: defaults),
            deviceBattery: deviceBattery,
            batteryTicker: batteryTicker,
            controllerDb: Self.makeControllerDb(
                defaults: defaults,
                cache: controllerDbCache,
                gateway: controllerDbGateway,
                ticker: controllerDbTicker
            ),
            identity: identity,
            mailer: mailer,
            deviceConditions: deviceConditions,
            benchTicker: benchTicker,
            benchClock: benchClock,
            phoneHaptics: phoneHaptics,
            nowPlaying: nowPlaying
        )
        Self.mintMoonlightIdentity(into: network)
    }

    private static func makeSteamPads(
        source: any ControllerSource,
        radio: @escaping SteamRadioFactory,
        clock: (any SteamClock)?,
        deviceBattery: any DeviceBattery
    ) -> SteamBluetoothPads {
        SteamBluetoothPads(
            processor: source.processor,
            feedback: source.feedback,
            makeRadio: radio,
            clock: clock,
            deviceBattery: deviceBattery
        )
    }

    private static func makeControllerDb(
        defaults: UserDefaults,
        cache: ControllerDbCache?,
        gateway: any ControllerDbGateway,
        ticker: any Ticker
    ) -> ControllerDbStore {
        ControllerDbStore(
            cache: cache ?? ControllerDbCache(directory: privateControllerDbFolder()),
            gateway: gateway,
            preferences: ControllerDbPreferenceStore(defaults: defaults),
            ticker: ticker
        )
    }

    /// The dish's Moonlight identity, RSA-2048 born in the keychain: minted
    /// off the main actor and off the Swift Concurrency cooperative pool, then
    /// adopted by the manager and the gateway it pairs and calls through.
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

    /// The setup walk on screen; nil while the cover is down.
    package var setup: SetupState? {
        setupSource.state
    }
}

/// The temporary folder a diagnostics bundle is written to before the mail
/// app takes it; iOS empties it on its own.
package func defaultDiagnosticsFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("Diagnostics", isDirectory: true)
}

/// A cache folder of a model's own, for a model the scene did not build,
/// which never downloads into it.
func privateControllerDbFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("controllers-\(UUID().uuidString)", isDirectory: true)
}
