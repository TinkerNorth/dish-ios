// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import CoreSpotlight
import DishCore
import DishEngine
import DishSharedUI
import SwiftUI
import UIKit

/// The one scene. The composition root's objects are made here once and
/// handed to the shell as environment values, and to App Intents as the
/// router its intents post through. It is not a view: the clock, the
/// defaults and the host's shared objects are allowed here and nowhere
/// under `UI/`, it is the one place the window is turned, and with its
/// `WindowReader` the one place the device and the window are read.
@MainActor
public struct DishScene: Scene {

    /// The model, the navigation store and the router App Intents post
    /// through, made the first time the kept build reads them.
    @State private var root: OnFirstUse<SceneRoot>
    @State private var queuedExternalPlan: QueuedExternalPlan?
    @State private var currentWindow = WindowFacts.phone
    private let orientation: OrientationLock
    private let updateAppShortcuts: @MainActor () -> Void
    /// The device, read once: an iPhone turns all ways except upside down, an
    /// iPad all four ways.
    private let idiom: DeviceIdiom
    @Environment(\.scenePhase) private var scenePhase

    /// `orientation` is the app delegate the `@main` app declared. Nothing
    /// is made here: SwiftUI calls this again on its own and keeps only the
    /// first build's state, so the root is made on first use.
    public init(orientation: OrientationLock, updateAppShortcuts: @escaping @MainActor () -> Void = {}) {
        self.orientation = orientation
        self.updateAppShortcuts = updateAppShortcuts
        let idiom = deviceIdiom(UIDevice.current.userInterfaceIdiom)
        self.idiom = idiom
        orientation.follow(screenOrientation(for: nil, idiom: idiom))
        _root = State(initialValue: OnFirstUse { SceneRoot(orientation: orientation, idiom: idiom) })
    }

    private var container: AppContainer {
        root.value.container
    }

    private var navigation: NavigationStore {
        root.value.navigation
    }

    public var body: some Scene {
        windowHandingIntentsTheRouter()
    }

    /// The window, once App Intents has the router. The body reads the root
    /// the kept build made, so the one router is handed over here, once,
    /// before any intent reaches the app.
    private func windowHandingIntentsTheRouter() -> some Scene {
        root.value.router.register { AppDependencyManager.shared.add(dependency: $0) }
        return WindowGroup {
            ShellView()
                .dishStores(container)
                .environment(navigation)
                .environment(\.settingsURL, URL(string: UIApplication.openSettingsURLString))
                .environment(\.appVersion, shortVersion(of: .main))
                .environment(\.thirdPartyNotice, root.value.thirdPartyNotice)
                .modifier(WindowReader { currentWindow = $0 })
                .preferredColorScheme(colorScheme(for: container.settingsStore.preferencesFacts.appearance))
                .onChange(
                    of: idleTimerDisabled(
                        sessions: container.connectionsStore.liveSessionsWithoutLatency,
                        preferences: container.settingsStore.preferencesFacts,
                        pictureHoldingAwake: container.playStore.pictureHoldingScreenAwake
                    ),
                    initial: true
                ) { holdScreenOn($1) }
                .onChange(of: screenOrientation(for: navigation.state.cover, idiom: idiom), initial: true) { turn(to: $1) }
                .onChange(of: navigation.state.cover) { _, _ in syncDisplayMetrics() }
                .onChange(of: navigation.state.sheet == nil) { _, cleared in
                    if cleared {
                        flushQueuedExternalPlanIfReady()
                    }
                }
                .onChange(of: navigation.state.dimmed) { _, dimmed in dim(dimmed) }
                .onChange(of: scenePhase, initial: true) { scenePhaseChanged($1) }
                .onChange(of: pairedExportEntries, initial: true) { _, _ in syncPairedExports() }
                .onOpenURL { handleOpenURL($0) }
                .onReceive(NotificationCenter.default.publisher(for: .dishQuickAction)) { handleQuickActionNotification($0) }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.willConnectNotification)) { _ in syncDisplayMetrics() }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { _ in syncDisplayMetrics() }
                .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in syncDisplayMetrics() }
                .onReceive(NotificationCenter.default.publisher(for: UIScreen.modeDidChangeNotification)) { _ in syncDisplayMetrics() }
                .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { _ in syncDisplayMetrics() }
        }
        .commands {
            DishCommands(
                connectionsStore: container.connectionsStore,
                controllersStore: container.controllersStore,
                navigation: navigation,
                isSplitTab: commandsSplitTab
            )
        }
    }

    private var commandsSplitTab: Bool {
        tabLayout(navigation.state.tab, window: currentWindow) == .split
    }

    private var pairedExportEntries: [PairedExportEntry] {
        container.connectionsStore.pairedConnectionsWithoutLatency.map { pc in
            PairedExportEntry(
                id: pc.id,
                name: connectionTitle(pc),
                address: pc.address,
                kind: pc.kind,
                stateRank: quickActionStateRank(pc.state)
            )
        }
    }

    private func syncPairedExports() {
        let paired = container.connectionsStore.pairedConnectionsWithoutLatency
        UIApplication.shared.shortcutItems = dynamicQuickActions(paired: paired).map(uiApplicationShortcutItem)
        updateAppShortcuts()
        root.value.spotlightSync.sync(paired.map(pcEntity))
    }

    private func handleOpenURL(_ url: URL) {
        guard let route = parseDishURL(url) else { return }
        let plan = dishURLPlan(
            route,
            canScan: container.connectionsStore.canScanLocalNetwork,
            controllers: container.controllersStore.controllersFacts.controllers,
            paired: container.connectionsStore.pairedConnectionsWithoutLatency
        )
        executeExternalPlan(plan, isDim: route == .dim)
    }

    private func handleQuickActionNotification(_ notification: Notification) {
        guard let action = notification.userInfo?[QuickAction.userInfoKey] as? QuickAction else { return }
        handleQuickAction(action)
    }

    private func handleQuickAction(_ action: QuickAction) {
        let plan = quickActionPlan(for: action, paired: container.connectionsStore.pairedConnectionsWithoutLatency)
        executeExternalPlan(plan, isDim: false)
    }

    private func executeExternalPlan(_ plan: DishURLPlan, isDim: Bool) {
        let completion = makeExternalCompletion(plan)
        if case .setup = navigation.state.cover, !isDim {
            executeExternalPlanOverSetup(plan, isDim: isDim, completion: completion)
            return
        }
        runPlanNow(plan, completion: completion)
    }

    private func executeExternalPlanOverSetup(_ plan: DishURLPlan, isDim: Bool, completion: (@MainActor () -> Void)?) {
        if isSetupWalkPastStageOne(container.controllersStore.setup) {
            if navigation.state.sheet != nil {
                queuedExternalPlan = QueuedExternalPlan(plan: plan, isDim: isDim)
                return
            }
            if navigation.state.dimmed {
                navigation.send(.wake)
            }
            navigation.deferGuardedSequence([.setupEnded(.skipped)]) {
                runPlanNow(plan, completion: completion)
            }
            return
        }
        let opensCover = plan.events.contains {
            switch $0 {
            case .openPlay, .openSetup: true
            default: false
            }
        }
        if !opensCover {
            navigation.send(.setupEnded(.skipped))
        }
        runPlanNow(plan, completion: completion)
    }

    private func flushQueuedExternalPlanIfReady() {
        guard navigation.state.sheet == nil, let queued = queuedExternalPlan else { return }
        queuedExternalPlan = nil
        executeExternalPlan(queued.plan, isDim: queued.isDim)
    }

    private func runPlanNow(_ plan: DishURLPlan, completion: (@MainActor () -> Void)?) {
        applyPlayAimIfNeeded(plan.aim)
        let events = adjustedDeepLinkEvents(plan.events, state: navigation.state)
        navigation.sendSequence(events, onComplete: completion)
    }

    private func applyPlayAimIfNeeded(_ aim: PlayAimTarget?) {
        guard let aim else { return }
        if isPlayCover(navigation.state.cover) {
            navigation.send(.closePlay)
        }
        switch aim {
        case let .mouse(connectionId): container.playStore.aimMouse(at: connectionId)
        case let .slot(slotId): container.playStore.aimPlay(at: slotId)
        }
    }

    private func makeExternalCompletion(_ plan: DishURLPlan) -> (@MainActor () -> Void)? {
        guard plan.startScan || plan.toastMessage != nil else { return nil }
        return {
            if plan.startScan {
                container.connectionsStore.startScan()
            }
            if let message = plan.toastMessage {
                navigation.showToast(ToastMessage(message: message, tone: .notice))
            }
        }
    }

    /// iOS suspends Dish in the background, so its sessions close the
    /// graceful way there and are reached for again on the way back.
    /// Wraps background close with `UIApplication.beginBackgroundTask` so the
    /// ordered `POST /api/screen {"video":"none"}` and `DELETE /api/connections/{id}`
    /// writes finish before iOS suspends the process.
    private func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            let app = UIApplication.shared
            let bgTask = root.value.backgroundCloseTask
            bgTask.begin(on: app)
            container.enteredBackground {
                bgTask.end(on: app)
            }
            dim(false)
        case .active:
            root.value.backgroundCloseTask.end(on: UIApplication.shared)
            orientation.bindQuickActionHandler { handleQuickAction($0) }
            syncDisplayMetrics()
            container.settingsStore.updateAcceptLanguage(Locale.preferredLanguages.first)
            container.enteredForeground()
            watchTouches()
            dim(navigation.state.dimmed)
        case .inactive:
            container.enteredInactive()
            dim(false)
        @unknown default: break
        }
    }

    private var windowScenes: [UIWindowScene] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    }

    private var activeKeyWindow: UIWindow? {
        windowScenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? windowScenes.first?.windows.first
    }

    private func syncDisplayMetrics() {
        let window = activeKeyWindow
        guard let screen = window?.windowScene?.screen ?? windowScenes.first?.screen else { return }
        let native = screen.nativeBounds
        let nativeLong = max(native.width, native.height)
        let nativeShort = min(native.width, native.height)
        let bounds = window?.bounds ?? .zero
        let useWindowBounds = !isPlayCover(navigation.state.cover) && bounds.width > 0 && bounds.height > 0
        let rawLong = useWindowBounds ? max(bounds.width, bounds.height) * screen.scale : nativeLong
        let rawShort = useWindowBounds ? min(bounds.width, bounds.height) * screen.scale : nativeShort
        let metrics = ScreenDisplayMetrics(
            widthPx: Int(min(rawLong, nativeLong).rounded()),
            heightPx: Int(min(rawShort, nativeShort).rounded()),
            maxFps: max(screen.maximumFramesPerSecond, 24),
            maxEdrHeadroom: Double(screen.potentialEDRHeadroom),
            currentEdrHeadroom: Double(screen.currentEDRHeadroom),
            hdrModes: ScreenHardwareCaps.availableHdrModes()
        )
        container.settingsStore.updateDisplayMetrics(metrics)
    }

    private func dim(_ dimmed: Bool) {
        guard let screen = activeKeyWindow?.windowScene?.screen ?? windowScenes.first?.screen else { return }
        root.value.dimmer.apply(dimmed, to: screen)
    }

    /// A watcher on every window, once: a touch restarts the low-power count
    /// and lifts the dim, wherever it lands.
    private func watchTouches() {
        let settings = container.settingsStore
        let navigation = navigation
        for window in windowScenes.flatMap(\.windows) where !(window.gestureRecognizers ?? []).contains(where: { $0 is TouchWatcher }) {
            let watcher = TouchWatcher(target: nil, action: nil)
            watcher.shouldBypassDebounce = { navigation.state.dimmed }
            watcher.onTouch = { touched(settings, navigation) }
            window.addGestureRecognizer(watcher)
        }
    }

    /// iOS locks the screen and suspends Dish unless the idle timer is off.
    private func holdScreenOn(_ disabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = disabled
    }

    /// The delegate answers with the new mask from now on. Root controllers
    /// refresh supported orientations BEFORE any geometry request so UIKit
    /// accepts the new mask, and iPad skips `requestGeometryUpdate` because
    /// iPadOS rotates multitasking windows with the device.
    private func turn(to screenOrientation: ScreenOrientation) {
        orientation.follow(screenOrientation)
        let mask = interfaceMask(screenOrientation)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            scene.windows.compactMap(\.rootViewController).forEach(refreshOrientations)
            if idiom != .pad {
                scene.requestGeometryUpdate(UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask))
            }
        }
    }
}

/// The composition root the scene keeps: the model over the device's
/// stores, sockets and battery, the navigation store over the model's intents, and
/// the router App Intents post through. TipKit is configured and the window
/// turned for the first time as it is made. The hardware's model identifier
/// is read here, once, for the port the device hosts a wired pad through.
@MainActor
private struct SceneRoot {
    let container: AppContainer
    let navigation: NavigationStore
    let router: IntentRouter
    /// Keeps the brightness the dim found, to give it back.
    let dimmer = ScreenDimmer()
    /// Holds the `UIApplication` background task across graceful background close.
    let backgroundCloseTask = BackgroundCloseTask()
    /// Serializes CoreSpotlight indexing so rapid Forget + update never race.
    let spotlightSync = SpotlightSyncController()
    /// Lazy cached reader/parser for `THIRD_PARTY.md` (zero launch I/O).
    let thirdPartyNotice = ThirdPartyNoticeStore { Dish.thirdPartyNotice(in: L10n.app.catalog.bundle) }

    init(orientation: OrientationLock, idiom: DeviceIdiom) {
        TipKitTips.configure(hidden: UserDefaults.standard.bool(forKey: TipKitTips.hiddenKey))
        let env = ProcessInfo.processInfo.environment
        let harness = UITestHarness.from(environment: env, defaults: .standard)
        let hardware = hardwareModel(machine: unameMachine(), simulated: env[simulatedModelKey])
        let seams = Self.makeSeams(hardware: hardware)
        let container = AppContainer(
            defaults: harness?.defaults ?? .standard,
            keyStore: harness?.keyStore ?? KeychainKeyStore(),
            pins: harness?.pins ?? CertPins(file: CertPins.defaultFile()),
            identityStore: harness != nil ? InMemoryInstallIdentityStore() : KeychainInstallIdentityStore(),
            networkOptions: harness?.networkOptions ?? .live,
            tips: StoreKitTipStore(),
            controllerSource: GameControllerInput(batteryTicker: TimerTicker(), deviceBattery: seams.deviceBattery),
            motionSensor: defaultMotionSensor(),
            deviceKind: deviceKind(idiom),
            steamRadio: { CoreBluetoothRadio(events: $0, queue: $1) },
            controllerDbGateway: liveControllerDbGateway(),
            controllerDbCache: ControllerDbCache(directory: ControllerDbCache.defaultDirectory()),
            seams: seams
        )
        harness?.apply(to: container)
        container.settingsStore.updateClientFormFactor(isTablet: idiom == .pad)
        container.onHostForgotten = { pcId in
            Task { await AppArtworkCache.shared.evictHost(pcId: pcId) }
        }
        container.settingsStore.updateNowPlayingTitle(L10n.app.pcSoundNowPlaying)
        container.settingsStore.updateAcceptLanguage(Locale.preferredLanguages.first)
        let navigation = makeNavigationStore(container: container)
        orientation.follow(screenOrientation(for: navigation.state.cover, idiom: idiom))
        self.container = container
        self.navigation = navigation
        router = makeIntentRouter(container: container, navigation: navigation)
    }

    private static func makeSeams(hardware: String) -> AppContainerSeams {
        let identity = DeviceIdentity(
            appVersion: shortVersion(of: .main),
            appBuild: buildVersion(of: .main),
            model: hardware,
            systemVersion: UIDevice.current.systemVersion
        )
        return AppContainerSeams.live(
            pasteboard: SystemPasteboard(),
            devicePort: devicePort(modelIdentifier: hardware),
            reachability: LiveNetworkReachability(),
            deviceBattery: SystemDeviceBattery(),
            identity: identity,
            mailer: DiagnosticsMailComposer(presenter: frontController),
            deviceConditions: SystemDeviceConditions(process: ProcessInfo.processInfo),
            nowPlaying: SystemNowPlayingController()
        )
    }
}

/// Serializes CoreSpotlight entity updates and cancels superseded tasks so a
/// rapid Forget followed by an update can never interleave out of order and
/// resurrect a forgotten PC in Spotlight.
@MainActor
private final class SpotlightSyncController {
    private var activeTask: Task<Void, Never>?

    func sync(_ entities: [PCEntity]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let previous = activeTask
        previous?.cancel()
        activeTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let index = CSSearchableIndex.default()
            try? await index.deleteAppEntities(ofType: PCEntity.self)
            guard !Task.isCancelled, !entities.isEmpty else { return }
            try? await index.indexAppEntities(entities)
        }
    }
}

private func uiApplicationShortcutItem(_ descriptor: QuickActionDescriptor) -> UIApplicationShortcutItem {
    let userInfo: [String: NSSecureCoding]? = descriptor.pcId.map { [QuickActionType.pcIdKey: $0 as NSString] }
    return UIApplicationShortcutItem(
        type: descriptor.type,
        localizedTitle: descriptor.title,
        localizedSubtitle: descriptor.subtitle,
        icon: UIApplicationShortcutIcon(systemImageName: descriptor.symbol),
        userInfo: userInfo
    )
}

/// A controller and everything it presents reread their orientations.
@MainActor
private func refreshOrientations(_ controller: UIViewController) {
    controller.setNeedsUpdateOfSupportedInterfaceOrientations()
    if let presented = controller.presentedViewController {
        refreshOrientations(presented)
    }
}

/// The bundle's marketing version, empty when the bundle carries none.
private func shortVersion(of bundle: Bundle) -> String {
    bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
}

/// The bundle's build number, empty when the bundle carries none.
private func buildVersion(of bundle: Bundle) -> String {
    bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
}

/// The controller on top of the foreground window, which the mail sheet is
/// presented over.
@MainActor
private func frontController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
    return topmostController(window?.rootViewController)
}

/// The system clipboard behind the model's `Pasteboard` seam: the one
/// place `UIPasteboard` is touched, so Diagnostics' Copy is an intent.
@MainActor
final class SystemPasteboard: Pasteboard {
    func copy(_ text: String) {
        UIPasteboard.general.string = text
    }
}

/// The iPhone's or iPad's own battery behind the model's `DeviceBattery`
/// seam: the one place `UIDevice`'s battery is read. iOS reports a level
/// only to an app that turned battery monitoring on, so it is turned on as
/// this is made, and stays on for the process.
@MainActor
final class SystemDeviceBattery: DeviceBattery {
    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    var reading: BatteryReading? {
        deviceBatteryReading(level: UIDevice.current.batteryLevel, state: UIDevice.current.batteryState)
    }
}

/// `UIDevice`'s battery as a reading; none while iOS knows neither its level
/// nor its state (monitoring off, or a simulator).
func deviceBatteryReading(level: Float, state: UIDevice.BatteryState) -> BatteryReading? {
    let reading = BatteryReading(level: batteryPercent(level), state: deviceChargeState(state))
    let saysNothing = reading.level == nil && reading.state == .unknown
    return saysNothing ? nil : reading
}

/// UIKit's charge state in the reading's words: unplugged is discharging.
private func deviceChargeState(_ state: UIDevice.BatteryState) -> BatteryChargeState {
    switch state {
    case .unplugged: .discharging
    case .charging: .charging
    case .full: .full
    case .unknown: .unknown
    @unknown default: .unknown
    }
}
