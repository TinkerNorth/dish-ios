// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import CoreSpotlight
import DishCore
import DishEngine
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
    /// THIRD_PARTY.md from the package's resource bundle, for the licenses page.
    private let notice = thirdPartyNotice(in: L10n.app.catalog.bundle)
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

    private var model: AppModel {
        root.value.model
    }

    private var navigation: NavigationStore {
        root.value.navigation
    }

    private var router: IntentRouter {
        root.value.router
    }

    public var body: some Scene {
        windowHandingIntentsTheRouter()
    }

    /// The window, once App Intents has the router. The body reads the root
    /// the kept build made, so the one router is handed over here, once,
    /// before any intent reaches the app.
    private func windowHandingIntentsTheRouter() -> some Scene {
        router.register { AppDependencyManager.shared.add(dependency: $0) }
        return WindowGroup {
            ShellView()
                .environment(model)
                .environment(navigation)
                .environment(\.settingsURL, URL(string: UIApplication.openSettingsURLString))
                .environment(\.appVersion, shortVersion(of: .main))
                .environment(\.thirdPartyNotice, notice)
                .modifier(WindowReader())
                .preferredColorScheme(colorScheme(for: model.preferencesFacts.appearance))
                .onChange(
                    of: idleTimerDisabled(sessions: model.sessionFacts.sessions, preferences: model.preferencesFacts),
                    initial: true
                ) { holdScreenOn($1) }
                .onChange(of: screenOrientation(for: navigation.state.cover, idiom: idiom), initial: true) { turn(to: $1) }
                .onChange(of: navigation.state.dimmed) { _, dimmed in dim(dimmed) }
                .onChange(of: scenePhase, initial: true) { scenePhaseChanged($1) }
                .onChange(of: pairedExportEntries, initial: true) { _, _ in syncPairedExports() }
                .onOpenURL { handleOpenURL($0) }
                .onReceive(NotificationCenter.default.publisher(for: .dishQuickAction)) { handleQuickActionNotification($0) }
        }
        .commands {
            DishCommands(model: model, navigation: navigation)
        }
    }

    private var pairedExportEntries: [PairedExportEntry] {
        model.pairedConnectionsWithoutLatency.map { pc in
            PairedExportEntry(
                id: pc.id,
                name: connectionTitle(pc),
                address: pc.address,
                kind: pc.kind,
                available: pc.state != .needsPairing
            )
        }
    }

    private func syncPairedExports() {
        let paired = model.pairedConnectionsWithoutLatency
        UIApplication.shared.shortcutItems = dynamicQuickActions(paired: paired).map(uiApplicationShortcutItem)
        updateAppShortcuts()
        syncSpotlightIndex(paired.map(pcEntity))
    }

    private func syncSpotlightIndex(_ entities: [PCEntity]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        Task {
            let index = CSSearchableIndex.default()
            try? await index.deleteAppEntities(ofType: PCEntity.self)
            if !entities.isEmpty {
                try? await index.indexAppEntities(entities)
            }
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard let route = parseDishURL(url) else { return }
        let connections = model.connectionsFacts
        let canScan = connections.localNetworkPrimed && connections.localNetwork != .denied
        let plan = dishURLPlan(route, canScan: canScan)
        for event in plan.events {
            navigation.send(event)
        }
        if plan.startScan {
            model.startScan()
        }
    }

    private func handleQuickActionNotification(_ notification: Notification) {
        guard let action = notification.userInfo?[QuickAction.userInfoKey] as? QuickAction else { return }
        handleQuickAction(action)
    }

    private func handleQuickAction(_ action: QuickAction) {
        for event in quickActionEvents(for: action) {
            navigation.send(event)
        }
    }

    /// iOS suspends Dish in the background, so its sessions close the
    /// graceful way there and are reached for again on the way back.
    private func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            model.enteredBackground()
            dim(false)
        case .active:
            orientation.bindQuickActionHandler { handleQuickAction($0) }
            model.enteredForeground()
            watchTouches()
            dim(navigation.state.dimmed)
        case .inactive:
            model.enteredInactive()
        @unknown default: break
        }
    }

    private var windowScenes: [UIWindowScene] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    }

    private func dim(_ dimmed: Bool) {
        guard let screen = windowScenes.first?.screen else { return }
        root.value.dimmer.apply(dimmed, to: screen)
    }

    /// A watcher on every window, once: a touch restarts the low-power count
    /// and lifts the dim, wherever it lands.
    private func watchTouches() {
        let model = model
        let navigation = navigation
        for window in windowScenes.flatMap(\.windows) where !(window.gestureRecognizers ?? []).contains(where: { $0 is TouchWatcher }) {
            let watcher = TouchWatcher(target: nil, action: nil)
            watcher.shouldBypassDebounce = { navigation.state.dimmed }
            watcher.onTouch = { touched(model, navigation) }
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
    let model: AppModel
    let navigation: NavigationStore
    let router: IntentRouter
    /// Keeps the brightness the dim found, to give it back.
    let dimmer = ScreenDimmer()

    init(orientation: OrientationLock, idiom: DeviceIdiom) {
        TipKitTips.configure(hidden: UserDefaults.standard.bool(forKey: TipKitTips.hiddenKey))
        let hardware = hardwareModel(machine: unameMachine(), simulated: ProcessInfo.processInfo.environment[simulatedModelKey])
        let identity = DeviceIdentity(
            appVersion: shortVersion(of: .main),
            appBuild: buildVersion(of: .main),
            model: hardware,
            systemVersion: UIDevice.current.systemVersion
        )
        let model = AppModel(
            defaults: .standard,
            pasteboard: SystemPasteboard(),
            deviceBattery: SystemDeviceBattery(),
            deviceKind: deviceKind(idiom),
            devicePort: devicePort(modelIdentifier: hardware),
            reachability: LiveNetworkReachability(),
            controllerDbGateway: liveControllerDbGateway(),
            controllerDbCache: ControllerDbCache(directory: ControllerDbCache.defaultDirectory()),
            identity: identity,
            mailer: DiagnosticsMailComposer(presenter: frontController),
            deviceConditions: SystemDeviceConditions(process: ProcessInfo.processInfo)
        )
        let navigation = NavigationStore(
            onboarding: model.onboarding,
            startSetup: { model.startSetup(setupStart($0)) },
            endSetup: model.endSetup,
            startPlay: model.openPlay,
            endPlay: model.closePlay,
            beginPairing: { model.beginPairing(serverId: $0) },
            cancelPairing: model.cancelPairing,
            cancelCustomConnection: model.cancelCustomConnection,
            connect: model.connect,
            learned: TipKitTips.learned
        )
        orientation.follow(screenOrientation(for: navigation.state.cover, idiom: idiom))
        self.model = model
        self.navigation = navigation
        router = makeIntentRouter(model: model, navigation: navigation)
    }
}

@MainActor
private func makeIntentRouter(model: AppModel, navigation: NavigationStore) -> IntentRouter {
    IntentRouter(
        send: { navigation.send($0) },
        paired: { model.pairedConnectionsWithoutLatency },
        sessions: { model.sessionFacts.sessions },
        stopStreaming: {
            let count = model.disconnectAllSessions()
            navigation.send(.closePlay)
            return count
        }
    )
}

/// Calm structural key for paired PC exports (CoreSpotlight, Quick Actions, App Shortcuts).
private struct PairedExportEntry: Equatable {
    let id: String
    let name: String
    let address: String
    let kind: ConnectionKind
    let available: Bool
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

/// A touch anywhere: the count starts over, and a dimmed screen wakes.
@MainActor
private func touched(_ model: AppModel, _ navigation: NavigationStore) {
    model.touched()
    if navigation.state.dimmed {
        navigation.send(.wake)
    }
}

/// The device the engine names itself for when the person gave it no name.
func deviceKind(_ idiom: DeviceIdiom) -> DeviceKind {
    switch idiom {
    case .phone: .phone
    case .pad: .pad
    }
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

/// The website's controller data over HTTPS, the one server of
/// TinkerNorth's the app asks anything of.
private func liveControllerDbGateway() -> any ControllerDbGateway {
    guard let base = URL(string: ControllerDbSchedule.baseURLString) else { return OfflineControllerDbGateway() }
    return ControllerDbHTTPClient(base: base)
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
