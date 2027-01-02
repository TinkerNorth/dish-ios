// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if os(tvOS)
import DishCore
import DishEngine
import DishSharedUI
import Foundation
import SwiftUI
import TVServices
import UIKit

/// Root tvOS `Scene` composition root (`D-97`):
/// - Wires `AppContainer` with Apple TV durable storage laws: Keychain `CertPins`,
///   `NSCachesDirectory` `ControllerDbCache`, `DeviceKind.tv`, `InertMotionSensor`,
///   `InertNowPlayingController`, `InertPasteboard`, `InertDeviceBattery`, and
///   `InertDiagnosticsMailer`.
/// - Syncs `UIScreen.maximumFramesPerSecond`, `UIScreen.calibratedLatency`, and
///   `UserDefaults` footprint + `UserDefaults.sizeLimitExceededNotification`.
/// - Publishes paired PCs & playable apps into App Group `group.com.tinkernorth.dish`
///   for `DishTVTopShelf` and routes `dish://play/<pcId>/<appId>` deep links.
@MainActor
public struct DishTVScene: Scene {
    @State private var root: TVOnFirstUse<TVSceneRoot>
    @Environment(\.scenePhase) private var scenePhase

    public init() {
        _root = State(initialValue: TVOnFirstUse { TVSceneRoot() })
    }

    private var container: AppContainer {
        root.value.container
    }

    private var playStore: PlaySessionStore {
        container.playStore
    }

    private var connectionsStore: ConnectionsStore {
        container.connectionsStore
    }

    private var libraryStore: LibraryStore {
        container.libraryStore
    }

    private var settingsStore: SettingsStore {
        container.settingsStore
    }

    private var shell: TVShellState {
        root.value.shell
    }

    public var body: some Scene {
        WindowGroup {
            TVShellView(
                appVersion: root.value.appVersion,
                thirdPartyNoticeText: root.value.thirdPartyNoticeText
            )
            .dishStores(container)
            .environment(shell)
            .preferredColorScheme(tvColorScheme(for: settingsStore.preferencesFacts.appearance))
            .onChange(
                of: playStore.pictureHoldingScreenAwake || connectionsStore.hasLiveBoundController,
                initial: true
            ) { _, awake in
                UIApplication.shared.isIdleTimerDisabled = awake
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                handleScenePhase(phase)
            }
            .onChange(of: topShelfSnapshot, initial: true) { _, snapshot in
                publishTopShelf(snapshot)
            }
            .task(id: topShelfSnapshot) {
                await syncTopShelfArtwork(for: topShelfSnapshot)
            }
            .task {
                syncDisplayAndStorageDiagnostics(limitExceeded: shell.displayDiagnostics.storageLimitExceeded)
            }
            .onOpenURL(perform: handleOpenURL)
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.modeDidChangeNotification)) { _ in
                syncDisplayAndStorageDiagnostics(limitExceeded: shell.displayDiagnostics.storageLimitExceeded)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { _ in
                syncDisplayAndStorageDiagnostics(limitExceeded: shell.displayDiagnostics.storageLimitExceeded)
            }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.sizeLimitExceededNotification)) { _ in
                syncDisplayAndStorageDiagnostics(limitExceeded: true)
            }
        }
    }

    private var topShelfSnapshot: TVTopShelfSnapshot {
        let cards = playStore.homePlayCardsFacts
        return TVTopShelfStore.makeSnapshot(
            paired: connectionsStore.pairedConnectionsWithoutLatency,
            screenPcs: cards.pcs,
            moonlightAppsByPc: cards.moonlightAppsByPc,
            desktopName: L10n.app.desktopApp
        )
    }

    private func publishTopShelf(_ snapshot: TVTopShelfSnapshot) {
        let groupDefaults = UserDefaults(suiteName: TVTopShelfSnapshot.appGroupIdentifier)
        if TVTopShelfStore.save(snapshot, to: groupDefaults) {
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
    }

    private func syncTopShelfArtwork(for snapshot: TVTopShelfSnapshot) async {
        guard let artDir = TVTopShelfSnapshot.sharedArtworkDirectory() else { return }
        if snapshot.pcs.isEmpty {
            AppArtworkCache.pruneTopShelfDirectory(artDir, keeping: [])
            return
        }
        var files: [String: String] = [:]
        let library = libraryStore
        for pc in snapshot.pcs {
            for app in pc.apps where app.kind != "desktop" {
                let kind: AppArtKind = app.kind == "launcher" ? .hero : .cover
                let maxPx = kind == .hero ? 960 : 540
                _ = await AppArtworkCache.shared.image(
                    pcId: pc.id,
                    appId: app.id,
                    kind: kind,
                    etag: nil,
                    maxPixelSize: maxPx,
                    fetch: { etag in await library.fetchAppArtworkBytes(pcId: pc.id, appId: app.id, kind: kind, ifNoneMatch: etag) }
                )
                if let rawData = await AppArtworkCache.shared.cachedRawBytes(pcId: pc.id, appId: app.id, kind: kind) {
                    let hash = AppArtworkCache.stableHashKey(pcId: pc.id, appId: app.id, kind: kind)
                    let fileName = "\(hash).jpg"
                    if AppArtworkCache.exportTopShelfThumbnail(
                        from: rawData,
                        to: artDir,
                        filename: fileName,
                        maxPixelSize: maxPx
                    ) {
                        files[TVTopShelfStore.artLookupKey(pcId: pc.id, appId: app.id)] = fileName
                    }
                }
            }
        }
        AppArtworkCache.pruneTopShelfDirectory(artDir, keeping: Set(files.values))
        guard !files.isEmpty, !Task.isCancelled else { return }
        let cards = playStore.homePlayCardsFacts
        let enriched = TVTopShelfStore.makeSnapshot(
            paired: connectionsStore.pairedConnectionsWithoutLatency,
            screenPcs: cards.pcs,
            moonlightAppsByPc: cards.moonlightAppsByPc,
            desktopName: L10n.app.desktopApp,
            artFiles: files
        )
        publishTopShelf(enriched)
    }

    private func handleOpenURL(_ url: URL) {
        guard let route = parseTVDishURL(url) else { return }
        shell.activeModal = nil
        switch route {
        case let .play(pcId, appId):
            shell.selectedTab = .home
            playStore.pressPlayAppTile(appId: appId, on: pcId, cardStaysInView: false)
        case let .app(pcId, appId):
            if playStore.hasActivePictureStream {
                playStore.leavePlayCover()
            }
            shell.openGameDetail(pcId: pcId, appId: appId)
        case let .pc(pcId):
            if playStore.hasActivePictureStream {
                playStore.leavePlayCover()
            }
            shell.openPcDetail(pcId)
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            let app = UIApplication.shared
            let bgTask = root.value.backgroundTask
            bgTask.begin(on: app)
            container.enteredBackground {
                bgTask.end(on: app)
            }
        case .active:
            root.value.backgroundTask.end(on: UIApplication.shared)
            syncDisplayAndStorageDiagnostics(limitExceeded: shell.displayDiagnostics.storageLimitExceeded)
            settingsStore.updateAcceptLanguage(Locale.preferredLanguages.first)
            container.enteredForeground()
        case .inactive:
            container.enteredInactive()
        @unknown default:
            break
        }
    }

    private func syncDisplayAndStorageDiagnostics(limitExceeded: Bool) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        let screen = activeWindow?.windowScene?.screen ?? scenes.first?.screen
        let maxFps = max(screen?.maximumFramesPerSecond ?? 60, 24)
        if let screen {
            let native = screen.nativeBounds
            let criteriaMatching = activeWindow?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? false
            let metrics = ScreenDisplayMetrics(
                widthPx: Int(max(native.width, native.height).rounded()),
                heightPx: Int(min(native.width, native.height).rounded()),
                maxFps: maxFps,
                maxEdrHeadroom: Double(screen.potentialEDRHeadroom),
                currentEdrHeadroom: Double(screen.currentEDRHeadroom),
                displayCriteriaMatchingEnabled: criteriaMatching,
                hdrModes: ScreenHardwareCaps.availableHdrModes()
            )
            settingsStore.updateDisplayMetrics(metrics)
        }
        let calibratedMs: Int? = if let latency = screen?.calibratedLatency, latency > 0 {
            Int((latency * 1000.0).rounded())
        } else {
            nil
        }
        let bytes = measureUserDefaultsBytes(root.value.defaults)
        shell.displayDiagnostics = TVDisplayDiagnostics(
            maxFramesPerSecond: maxFps,
            calibratedLatencyMs: calibratedMs,
            userDefaultsBytes: bytes,
            storageLimitExceeded: limitExceeded
        )
    }
}

@MainActor
private final class TVOnFirstUse<Value> {
    private let make: () -> Value
    private var made: Value?

    init(_ make: @escaping () -> Value) {
        self.make = make
    }

    var value: Value {
        if let made {
            return made
        }
        let fresh = make()
        made = fresh
        return fresh
    }
}

@MainActor
private final class TVBackgroundCloseTask {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    func begin(on app: UIApplication) {
        end(on: app)
        identifier = app.beginBackgroundTask(withName: "DishTVBackgroundClose") { [weak self] in
            Task { @MainActor [weak self] in
                self?.end(on: app)
            }
        }
    }

    func end(on app: UIApplication) {
        guard identifier != .invalid else { return }
        let current = identifier
        identifier = .invalid
        app.endBackgroundTask(current)
    }
}

@MainActor
private struct TVSceneRoot {
    let container: AppContainer
    let shell: TVShellState
    let defaults: UserDefaults
    let appVersion: String
    let thirdPartyNoticeText: String?
    let backgroundTask = TVBackgroundCloseTask()

    init() {
        let env = ProcessInfo.processInfo.environment
        let harness = TVUITestHarness.from(environment: env, defaults: .standard)
        let resolvedDefaults = harness?.defaults ?? .standard
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let hardware = env["SIMULATOR_MODEL_IDENTIFIER"] ?? tvUnameMachine()
        let identity = DeviceIdentity(
            appVersion: version,
            appBuild: build,
            model: hardware,
            systemVersion: UIDevice.current.systemVersion
        )
        container = Self.makeContainer(defaults: resolvedDefaults, harness: harness, identity: identity)
        shell = TVShellState()
        defaults = resolvedDefaults
        appVersion = version
        if let url = L10n.app.catalog.bundle.url(forResource: "THIRD_PARTY", withExtension: "md") {
            thirdPartyNoticeText = try? String(contentsOf: url, encoding: .utf8)
        } else {
            thirdPartyNoticeText = nil
        }
    }

    private static func makeContainer(
        defaults: UserDefaults,
        harness: TVUITestHarness?,
        identity: DeviceIdentity
    ) -> AppContainer {
        let gateway: any ControllerDbGateway = URL(string: ControllerDbSchedule.baseURLString)
            .map { ControllerDbHTTPClient(base: $0) } ?? OfflineControllerDbGateway()
        let seams = AppContainerSeams.live(
            pasteboard: InertPasteboard(),
            devicePort: .usbC,
            reachability: LiveNetworkReachability(),
            deviceBattery: InertDeviceBattery(),
            identity: identity,
            mailer: InertDiagnosticsMailer(),
            deviceConditions: SystemDeviceConditions(process: ProcessInfo.processInfo),
            nowPlaying: InertNowPlayingController()
        )
        let container = AppContainer(
            defaults: defaults,
            keyStore: harness?.keyStore ?? KeychainKeyStore(),
            pins: harness?.pins ?? CertPins.defaultPins(),
            identityStore: harness != nil ? InMemoryInstallIdentityStore() : KeychainInstallIdentityStore(),
            networkOptions: harness?.networkOptions ?? .live,
            tips: StoreKitTipStore(),
            controllerSource: GameControllerInput(batteryTicker: TimerTicker(), deviceBattery: seams.deviceBattery),
            motionSensor: InertMotionSensor(),
            deviceKind: .tv,
            steamRadio: { CoreBluetoothRadio(events: $0, queue: $1) },
            controllerDbGateway: gateway,
            controllerDbCache: ControllerDbCache(directory: ControllerDbCache.defaultDirectory()),
            seams: seams
        )
        harness?.apply(to: container)
        container.settingsStore.updateClientFormFactor(isTablet: false)
        container.onHostForgotten = { pcId in
            Task { await AppArtworkCache.shared.evictHost(pcId: pcId) }
        }
        container.settingsStore.updateAcceptLanguage(Locale.preferredLanguages.first)
        return container
    }
}

/// Loopback UI test harness read strictly when `DishTVUITests` launches
/// `DishTVApp` with `DISH_UI_TEST_SATELLITES` set in its environment.
private struct TVUITestHarness {
    let defaults: UserDefaults
    let keyStore: any KeyStore
    let pins: CertPins
    let networkOptions: NetworkStack.Options
    let closeWatchSeconds: TimeInterval?
    let overlayHideSeconds: TimeInterval?

    private struct SeedServer: Decodable {
        let name: String
        let ip: String
        let udpPort: Int
        let pairPort: Int
        let httpPort: Int
        let machineId: String
    }

    static func from(environment: [String: String], defaults: UserDefaults) -> TVUITestHarness? {
        guard let raw = environment["DISH_UI_TEST_SATELLITES"],
              let data = raw.data(using: .utf8),
              let seeds = try? JSONDecoder().decode([SeedServer].self, from: data) else { return nil }
        let servers = seeds.map {
            DiscoveredServer(
                name: $0.name,
                ip: $0.ip,
                udpPort: $0.udpPort,
                pairPort: $0.pairPort,
                httpPort: $0.httpPort,
                machineId: $0.machineId,
                source: .mdns
            )
        }
        let isolated = makeIsolatedDefaults(environment: environment, source: defaults)
        let keyStore = parseKeyStore(environment["DISH_UI_TEST_PAIRING_KEYS"])
        let pinFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("dish-tv-uitest-pins-\(UUID().uuidString).json")
        let discovery = WifiConnectionManager.DiscoveryPaths(
            scan: { WifiConnectionManager.ScanResult(mdns: servers, localNetworkDenied: false) },
            startContinuous: { onUpdate in
                Task { @MainActor in onUpdate(servers, false) }
                return WifiConnectionManager.ContinuousDiscoveryHandle(cancel: {})
            }
        )
        return TVUITestHarness(
            defaults: isolated,
            keyStore: keyStore,
            pins: CertPins(file: pinFile),
            networkOptions: NetworkStack.Options(
                approvalPolling: WifiConnectionManager.ApprovalPolling(intervalMs: 250, timeoutMs: 120_000),
                discovery: discovery
            ),
            closeWatchSeconds: environment["DISH_UI_TEST_CLOSE_WATCH_SECONDS"].flatMap(TimeInterval.init),
            overlayHideSeconds: environment["DISH_UI_TEST_OVERLAY_HIDE_SECONDS"].flatMap(TimeInterval.init)
        )
    }

    private static func makeIsolatedDefaults(environment: [String: String], source: UserDefaults) -> UserDefaults {
        let suiteName = "com.tinkernorth.dish.tvuitest.\(UUID().uuidString)"
        let isolated = UserDefaults(suiteName: suiteName) ?? source
        for (key, value) in source.volatileDomain(forName: UserDefaults.argumentDomain) {
            isolated.set(value, forKey: key)
        }
        if let remembered = environment["DISH_UI_TEST_REMEMBERED_WIFI"] {
            isolated.set(Data(remembered.utf8), forKey: "wifi_list")
        }
        return isolated
    }

    private static func parseKeyStore(_ rawKeys: String?) -> InMemoryKeyStore {
        let keyStore = InMemoryKeyStore()
        if let rawKeys,
           let keyData = rawKeys.data(using: .utf8),
           let keys = try? JSONDecoder().decode([String: String].self, from: keyData)
        {
            for (serverId, hex) in keys {
                keyStore.setPairingKeyHex(hex, for: serverId)
            }
        }
        return keyStore
    }

    @MainActor
    func apply(to container: AppContainer) {
        container.screen.enableAudioHardware = false
        if let closeWatchSeconds {
            container.screen.closeAppWatchDuration = closeWatchSeconds
        }
        if let overlayHideSeconds {
            container.playOverlay.autoHideDuration = overlayHideSeconds
        }
    }
}

private func tvColorScheme(for appearance: Appearance) -> ColorScheme? {
    switch appearance {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
}

private func tvUnameMachine() -> String {
    var system = utsname()
    uname(&system)
    return withUnsafePointer(to: &system.machine) { machine in
        machine.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: machine.pointee)) {
            String(cString: $0)
        }
    }
}

private func measureUserDefaultsBytes(_ defaults: UserDefaults) -> Int {
    let dict = defaults.dictionaryRepresentation()
    let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    return data?.count ?? 0
}
#endif
